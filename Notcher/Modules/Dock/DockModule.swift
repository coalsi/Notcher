//
//  DockModule.swift
//  Notcher
//
//  A dock in the notch's style along the bottom of the screen, in place of
//  Apple's.
//
//  There is one dock, so this module's per-display switch means something a
//  little different from the others': it says which displays the dock may sit
//  on. It lives on one of them at a time and moves to another when the pointer
//  rests against that display's bottom edge.
//
//  While the dock is up, Apple's Dock is kept out of sight. It comes back
//  whenever this one goes: switched off, none of its displays connected, or
//  Notcher quitting. The one exception is logging out or shutting down with
//  Notcher set to open at login — it will hide the Dock again a moment after
//  the next login, so restoring it would only make it flash.
//

import SwiftUI
import Combine

@MainActor
final class DockModule: Module {
    static let moduleID = "dock"

    let settings = DockSettings()

    /// False when the app is only rendering its own views (see
    /// `ScreenshotExporter`): no dock is put up and Apple's is left alone.
    private let isLive: Bool
    /// Made on first use: reading the pinned apps is wasted on anyone who
    /// never switches the dock on.
    private lazy var model = DockModel(settings: settings)
    private var controller: DockWindowController?
    private var isShowing = false
    /// When the Mac last said it was logging out or shutting down.
    private var powerOffAt: Date?
    private var powerOffObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()

    init(live: Bool = true) {
        isLive = live
        super.init(id: Self.moduleID, name: "Dock", icon: "dock.rectangle")

        // Republish so the menu's status line follows the settings.
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        guard live else { return }
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.powerOffAt = Date() }
        }
    }

    // MARK: Reconciliation

    override func reconcile(_ topology: DisplayTopology, suspended: Bool) {
        guard isLive else { return }
        // Asleep, or the displays still settling after a wake: leave this dock
        // and Apple's exactly as they are until the picture is clear.
        controller?.isAsleep = suspended
        guard !suspended, !topology.isEmpty else { return }

        let displays = topology.displays.filter { isEnabled(on: $0.key) }
        if displays.isEmpty {
            hide()
        } else {
            show(on: displays)
        }
    }

    private func show(on displays: [DisplaySnapshot]) {
        let controller = self.controller ?? makeController()
        if !isShowing {
            isShowing = true
            model.start()
            AppleDock.hide()
            Log.shared.log(.info, "Dock: on")
        }
        controller.show(on: displays)
    }

    private func hide() {
        if isShowing {
            isShowing = false
            controller?.close()
            model.stop()
            Log.shared.log(.info, "Dock: off")
        }
        // Not only after `show`: this also puts back a Dock left hidden by a
        // run that was killed before it could. It does nothing otherwise.
        AppleDock.restore()
    }

    private func makeController() -> DockWindowController {
        let controller = DockWindowController(model: model)
        controller.onOpenSettings = {
            MenuNavigation.shared.present(.module(Self.moduleID))
        }
        self.controller = controller
        return controller
    }

    override func teardown() {
        guard isLive else { return }
        if isShowing {
            isShowing = false
            controller?.close()
            model.stop()
        }
        // Logging out with Notcher due back at the next login: Apple's Dock
        // stays hidden rather than flashing up on the way out. Only just after
        // the Mac said so — a log out can be cancelled, and a Quit long after
        // must not leave nothing running and no Dock.
        let loggingOut = powerOffAt.map { Date().timeIntervalSince($0) < 60 } ?? false
        if !(loggingOut && LaunchAtLogin.isEnabled) {
            AppleDock.restore()
        }
    }

    // MARK: Menu

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        return ModuleStatus("\(settings.style.title) · \(settings.autoHide ? "hides when not in use" : "always showing")")
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(DockDetail(settings: settings) { [weak self] in
            self?.model.reloadFromAppleDock()
        })
    }
}

// MARK: - Settings page

private struct DockDetail: View {
    @ObservedObject var settings: DockSettings
    let reloadApps: () -> Void

    var body: some View {
        MenuSection("Look") {
            MenuRow("Style") {
                Picker("", selection: $settings.style) {
                    ForEach(DockStyle.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                .pickerStyle(.segmented)
            }
            MenuFootnote("Slim sinks the icons into the bottom edge of the screen and lifts the one under the pointer.")

            Toggle(isOn: $settings.autoHide) {
                Text("Hide when not in use").font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            MenuFootnote("Push the pointer against the bottom of the screen to bring it back.")
        }

        MenuSection("Info block") {
            Toggle(isOn: $settings.showsInfo) {
                Text("Show after the Trash").font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            ForEach(InfoColumn.allCases, id: \.self) { column in
                MenuToggle(
                    label: column.title,
                    isOn: Binding(
                        get: { settings.infoColumns.contains(column) },
                        set: { settings.setColumn(column, shown: $0) }
                    )
                )
            }
            .disabled(!settings.showsInfo)
            MenuFootnote("Click a column to act on it: play or pause, or open Calendar, Activity Monitor or Network settings.")
        }

        MenuSection("Apps") {
            MenuActionRow(label: "Reload apps from Apple’s Dock", icon: "arrow.triangle.2.circlepath", action: reloadApps)
            MenuFootnote("Drag an app onto the dock to keep it there, drag one off to remove it, or drag along it to reorder. Reloading replaces the list with the apps in Apple’s Dock.")
        }

        MenuFootnote("There is one dock. Switched on for several displays, it moves to whichever one you rest the pointer at the bottom of. Apple’s Dock stays out of sight while this one is on, and comes back when it is switched off or Notcher quits.")
    }
}
