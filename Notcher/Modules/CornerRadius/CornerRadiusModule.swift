//
//  CornerRadiusModule.swift
//  Notcher
//
//  Rounds off the physical corners of each display with black overlays.
//
//  Unlike the notch modules this is an effect module: it draws on every enabled
//  display at once. Reconciliation is a three-way diff — remove overlays for
//  displays that went away or were switched off, add them for new ones, and
//  resize the rest in place.
//
//  Corner windows are keyed by display ID and looked up from the topology
//  snapshot each pass. The previous version stored the `NSScreen` object itself,
//  which macOS invalidates on reconfiguration, so overlays were positioned from
//  stale frames after a resolution change.
//

import SwiftUI
import Combine

@MainActor
final class CornerRadiusModule: Module {
    private let settings = CornerRadiusSettings.shared
    private var overlays: [CGDirectDisplayID: CornerOverlayGroup] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(id: "cornerradius", name: "Corner Radius", icon: "rectangle.roundedtop", category: .effect)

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
    }

    override func reconcile(_ topology: DisplayTopology, suspended: Bool) {
        guard isEnabled, !suspended else {
            removeAll()
            return
        }

        let size = settings.currentSize
        let corners = settings.enabledCorners

        // Displays that should have overlays right now.
        let wanted = Set(
            topology.displays
                .filter { settings.isDisplayEnabled($0.id) }
                .map(\.id)
        )

        // Drop overlays for displays that disappeared or were switched off.
        for id in Set(overlays.keys).subtracting(wanted) {
            overlays[id]?.dismiss()
            overlays.removeValue(forKey: id)
        }

        // Create or update the rest.
        for display in topology.displays where wanted.contains(display.id) {
            if let existing = overlays[display.id] {
                existing.apply(frame: display.frame, size: size, corners: corners)
            } else {
                let group = CornerOverlayGroup()
                group.apply(frame: display.frame, size: size, corners: corners)
                overlays[display.id] = group
            }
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

    override var status: ModuleStatus {
        guard isEnabled else { return .off }

        let active = overlays.count
        guard active > 0 else {
            return ModuleStatus("No displays enabled", tone: .warning)
        }

        let displays = active == 1 ? "1 display" : "\(active) displays"
        let corners = settings.enabledCorners.count
        let cornerText = corners == 4 ? "all corners" : "\(corners) corners"
        return ModuleStatus("\(displays) · \(Int(settings.currentSize))px · \(cornerText)")
    }

    override var detailView: AnyView {
        AnyView(CornerRadiusDetail(module: self))
    }

    var moduleSettings: CornerRadiusSettings { settings }
}

// MARK: - Overlay windows

/// The four corner windows belonging to one display.
@MainActor
private final class CornerOverlayGroup {
    private var windows: [ScreenCorner: NSWindow] = [:]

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

// MARK: - Settings page

private struct CornerRadiusDetail: View {
    @ObservedObject var module: CornerRadiusModule
    @ObservedObject private var coordinator = DisplayCoordinator.shared
    @ObservedObject private var settings: CornerRadiusSettings

    init(module: CornerRadiusModule) {
        self.module = module
        self.settings = module.moduleSettings
    }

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
        }

        MenuSection("Displays") {
            if coordinator.topology.displays.isEmpty {
                MenuFootnote("No displays detected.")
            } else {
                ForEach(coordinator.topology.displays) { display in
                    MenuToggle(
                        label: display.name.isEmpty ? "Display \(display.id)" : display.name,
                        isOn: Binding(
                            get: { settings.isDisplayEnabled(display.id) },
                            set: { settings.setDisplay(display.id, enabled: $0) }
                        )
                    )
                }
            }
            MenuFootnote("Rounds the physical corners of each selected screen. The overlays never intercept clicks.")
        }
    }
}
