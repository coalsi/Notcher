//
//  AppDelegate.swift
//  Notcher
//
//  Application lifecycle: builds the status item and wires up the registry.
//
//  Note what is *absent* here: this delegate observes no display or power
//  notifications. `DisplayCoordinator` owns those, and `ModuleRegistry` fans
//  them out. In the previous app this class reacted to screen changes directly,
//  competing with the modules' own handlers.
//

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let registry = ModuleRegistry.shared
    private let log = Log.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.install()

        // Install-time hook: register the login item and exit without building
        // any UI. SMAppService can only register the bundle it is called from,
        // so this cannot be done from a script or another process.
        if CommandLine.arguments.contains("--register-login-item") {
            let registered = LaunchAtLogin.set(true)
            log.log(.info, "Login item registration requested — \(registered ? "succeeded" : "failed")")
            FileHandle.standardOutput.write(Data((registered ? "registered\n" : "failed\n").utf8))
            log.flush()
            exit(registered ? 0 : 1)
        }

        Migration.runIfNeeded()

        DisplayCoordinator.shared.start()

        registry.register(ClaudeStatsModule(slot: .primary))
        registry.register(ClaudeStatsModule(slot: .secondary))
        registry.register(MusicNotchModule())
        registry.register(CornerRadiusModule())
        registry.start()

        CursorConcealer.shared.start()

        setupStatusItem()

        ScreenshotExporter.runIfRequested(registry: registry)

        log.log(.info, "Startup complete — \(registry.modules.count) modules")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Before anything else: never leave the user without a pointer.
        CursorConcealer.shared.stop()
        registry.teardownAll()
        log.log(.info, "Notcher terminating")
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = makeMenuBarIcon()
        item.button?.action = #selector(togglePopover)
        item.button?.target = self
        statusItem = item
    }

    @objc private func togglePopover() {
        if let popover, popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    /// Build the popover once and keep it.
    ///
    /// Recreating it per open discarded the SwiftUI state inside and forced a
    /// fresh layout pass each time. `contentSize` is set once and never
    /// changes, and `sizingOptions` is deliberately *not* used — letting the
    /// popover size itself to its content is what allowed it to resize, and
    /// therefore jump, while the content animated.
    private func makePopover() -> NSPopover {
        let hosting = NSHostingController(
            rootView: NotcherMenuView(registry: registry)
        )
        hosting.view.frame.size = NSSize(
            width: MenuMetrics.width,
            height: MenuMetrics.height
        )

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = NSSize(width: MenuMetrics.width, height: MenuMetrics.height)
        popover.contentViewController = hosting
        popover.delegate = self
        return popover
    }

    private func showPopover() {
        guard let button = statusItem?.button else { return }

        let popover = self.popover ?? makePopover()
        self.popover = popover

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func closePopover() {
        popover?.performClose(nil)
    }
}

// MARK: - NSPopoverDelegate

extension AppDelegate: NSPopoverDelegate {
    /// Start each session at the module list rather than wherever the menu was
    /// last dismissed.
    func popoverDidClose(_ notification: Notification) {
        MenuNavigation.shared.reset()
    }
}
