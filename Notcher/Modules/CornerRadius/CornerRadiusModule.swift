//
//  CornerRadiusModule.swift
//  Notcher
//
//  Rounds off the physical corners of each display with black overlays.
//
//  Unlike the notch widgets this module owns its windows, and draws on every
//  display it is switched on for, each with its own settings.
//  Reconciliation is a three-way diff — remove overlays for displays that went
//  away or were switched off, add them for new ones, and resize the rest in
//  place.
//
//  Corner windows are keyed by display ID and looked up from the topology
//  snapshot each pass. An `NSScreen` object is never kept: macOS invalidates
//  those on reconfiguration, and its frame would be stale after a resolution
//  change.
//

import SwiftUI
import Combine

@MainActor
final class CornerRadiusModule: Module {
    private var settingsByDisplay: [String: CornerRadiusSettings] = [:]
    private var overlays: [CGDirectDisplayID: CornerOverlayGroup] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(id: "cornerradius", name: "Corner Radius", icon: "rectangle.roundedtop")
    }

    /// This display's settings, created on first use.
    func settings(for display: String) -> CornerRadiusSettings {
        if let existing = settingsByDisplay[display] { return existing }
        let settings = CornerRadiusSettings(display: display)
        settingsByDisplay[display] = settings
        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.setNeedsReconcile()
                    // Republish so the menu's status line picks up the new
                    // size and corner count.
                    self?.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        return settings
    }

    override func reconcile(_ topology: DisplayTopology, suspended: Bool) {
        guard isEnabled, !suspended else {
            removeAll()
            return
        }

        // Displays that should have overlays right now.
        let wanted = topology.displays.filter { isEnabled(on: $0.key) }
        let wantedIDs = Set(wanted.map(\.id))

        // Drop overlays for displays that disappeared or were switched off.
        for id in Set(overlays.keys).subtracting(wantedIDs) {
            overlays[id]?.dismiss()
            overlays.removeValue(forKey: id)
        }

        // Create or update the rest, each from its own display's settings.
        for display in wanted {
            let settings = settings(for: display.key)
            let group = overlays[display.id] ?? CornerOverlayGroup()
            group.apply(frame: display.frame, size: settings.currentSize, corners: settings.enabledCorners)
            overlays[display.id] = group
        }
    }

    override func teardown() {
        removeAll()
    }

    private func removeAll() {
        guard !overlays.isEmpty else { return }
        for group in overlays.values { group.dismiss() }
        overlays.removeAll()
    }

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        let settings = settings(for: display)
        let corners = settings.enabledCorners.count
        guard corners > 0 else { return ModuleStatus("No corners selected", tone: .warning) }
        let cornerText = corners == 4 ? "all corners" : corners == 1 ? "1 corner" : "\(corners) corners"
        return ModuleStatus("\(Int(settings.currentSize))px · \(cornerText)")
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(CornerRadiusDetail(settings: settings(for: display)))
    }
}

// MARK: - Overlay windows

/// The four corner windows belonging to one display.
@MainActor
private final class CornerOverlayGroup {
    private var windows: [ScreenCorner: NSWindow] = [:]

    /// Does nothing for a corner already where it should be, so a reconcile
    /// pass that changed nothing here redraws nothing here.
    func apply(frame: CGRect, size: CGFloat, corners: Set<ScreenCorner>) {
        for corner in ScreenCorner.allCases {
            guard corners.contains(corner) else {
                if let existing = windows[corner] {
                    CursorConcealer.shared.removeRegion(for: existing)
                    existing.orderOut(nil)
                    existing.close()
                }
                windows.removeValue(forKey: corner)
                continue
            }

            let window = windows[corner] ?? makeWindow(for: corner)
            windows[corner] = window

            let origin: NSPoint
            switch corner {
            case .topLeft:     origin = NSPoint(x: frame.minX, y: frame.maxY - size)
            case .topRight:    origin = NSPoint(x: frame.maxX - size, y: frame.maxY - size)
            case .bottomLeft:  origin = NSPoint(x: frame.minX, y: frame.minY)
            case .bottomRight: origin = NSPoint(x: frame.maxX - size, y: frame.minY)
            }

            let frame = NSRect(origin: origin, size: NSSize(width: size, height: size))
            guard window.frame != frame || !window.isVisible else { continue }
            window.setFrame(frame, display: true)

            // Only the wedge outside the curve is painted, so only that part
            // should swallow the pointer.
            CursorConcealer.shared.setRegion(
                .cornerWedge(frame: frame, corner: corner),
                for: window
            )
            // The hosting view is created once per window; only its size changes.
            (window.contentView as? NSHostingView<CornerView>)?.rootView =
                CornerView(corner: corner, size: size)
            window.orderFrontRegardless()
        }
    }

    private func makeWindow(for corner: ScreenCorner) -> NSWindow {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CornerView(corner: corner, size: 20))
        return window
    }

    /// Close every window in the group.
    ///
    /// As with `NotchWindowController`, there is no `deinit` backstop — a
    /// nonisolated `deinit` cannot safely touch these main-actor-owned windows.
    /// The module calls this on every path that drops a group.
    func dismiss() {
        for window in windows.values {
            CursorConcealer.shared.removeRegion(for: window)
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }
}

private struct CornerView: View {
    let corner: ScreenCorner
    let size: CGFloat

    var body: some View {
        CornerShape(corner: corner)
            .fill(Color.black)
            .frame(width: size, height: size)
    }
}

// MARK: - Settings page

private struct CornerRadiusDetail: View {
    @ObservedObject var settings: CornerRadiusSettings

    var body: some View {
        MenuSection("Size") {
            MenuRow("Radius") {
                Picker("", selection: $settings.sizePreset) {
                    ForEach(RadiusSize.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }

            if settings.sizePreset == .custom {
                HStack(spacing: 8) {
                    Slider(value: $settings.customSize, in: 1...100, step: 1)
                    Text("\(Int(settings.customSize))px")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }

        MenuSection("Corners") {
            ForEach(ScreenCorner.allCases) { corner in
                MenuToggle(
                    label: corner.displayName,
                    isOn: Binding(
                        get: { settings.enabledCorners.contains(corner) },
                        set: { settings.setCorner(corner, enabled: $0) }
                    )
                )
            }
            MenuFootnote("Rounds the physical corners of this display. The overlays never intercept clicks.")
        }
    }
}
