//
//  AppDelegate.swift
//  Notcher
//
//  Application lifecycle: builds the status item and wires up the registry.
//
//  Note what is *absent* here: this delegate observes no display or power
//  notifications. `DisplayCoordinator` owns those, and `ModuleRegistry` fans
//  them out, so nothing else reacts to a screen change on its own.
//
//  Every orderly way of stopping — Quit, `killall Notcher`, Ctrl-C, logging
//  out — runs through `applicationWillTerminate`, because that is where the
//  pointer and Apple's Dock are given back. A crash starts `--restore-dock` on
//  its way down (see `Log.runOnCrash`); only `kill -9` gets past both.
//
//  Command-line flags:
//    --register-login-item        Set Notcher to open at login, and exit.
//    --restore-dock               Quit Notcher if it is running, put Apple's
//                                 Dock back, and exit.
//    --export-screenshots <dir>   Render the app's own views to PNG, and exit.
//

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let registry = ModuleRegistry.shared
    private let log = Log.shared
    private var signalSources: [DispatchSourceSignal] = []
    /// Notcher made itself the active app to show the menu, and gives that up
    /// when the menu closes.
    private var activatedForMenu = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.install()
        let arguments = CommandLine.arguments

        // Install-time hook: register the login item and exit without building
        // any UI. SMAppService can only register the bundle it is called from,
        // so this cannot be done from a script or another process.
        if arguments.contains("--register-login-item") {
            let registered = LaunchAtLogin.set(true)
            log.log(.info, "Login item registration requested — \(registered ? "succeeded" : "failed")")
            FileHandle.standardOutput.write(Data((registered ? "registered\n" : "failed\n").utf8))
            log.flush()
            exit(registered ? 0 : 1)
        }

        if arguments.contains("--restore-dock") {
            restoreDockAndExit()
        }

        // An export renders views beside the running app and touches nothing
        // else; anything more than one real Notcher would draw everything twice.
        let exporting = arguments.contains(ScreenshotExporter.flag)
        if exporting, ScreenshotExporter.directory(in: arguments) == nil {
            FileHandle.standardError.write(Data("usage: Notcher \(ScreenshotExporter.flag) <directory>\n".utf8))
            exit(64)
        }
        if !exporting, !otherInstances.isEmpty {
            log.log(.info, "Another Notcher is already running — exiting")
            log.flush()
            exit(0)
        }

        installSignalHandlers()

        DisplayCoordinator.shared.start()

        // Needs the display list, and must run before modules read their
        // per-display state.
        Migration.runPerDisplayIfNeeded(topology: DisplayCoordinator.shared.topology)

        registry.register(ClaudeStatsModule())
        registry.register(CodexModule())
        registry.register(MusicNotchModule())
        registry.register(MemoryModule())
        registry.register(CornerRadiusModule())
        registry.register(DockModule(live: !exporting))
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

    private var otherInstances: [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0 != NSRunningApplication.current && !$0.isTerminated }
    }

    /// `--restore-dock`: for a Notcher that went down with its dock on and
    /// could not put Apple's back. A Notcher that is running is asked to quit
    /// first, which has it put the Dock back itself; whatever is still hidden
    /// after that is put back here.
    private func restoreDockAndExit() -> Never {
        let others = otherInstances
        others.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while others.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        AppleDock.restore(orphaned: true)
        log.flush()
        exit(0)
    }

    /// Turn SIGTERM, SIGINT and SIGHUP into a normal quit.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = makeMenuBarIcon()
        item.button?.action = #selector(togglePopover)
        item.button?.target = self
        statusItem = item

        // For things outside the menu that lead into it, like the dock's
        // "Dock Settings…". Notcher is never the active app otherwise, and a
        // popover in an inactive app does not close when clicked away from.
        MenuNavigation.shared.presenter = { [weak self] in
            self?.activatedForMenu = true
            NSApp.activate()
            self?.showPopover()
        }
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

        // The menu controls the display it was opened on. The click is the
        // most direct evidence of which one that is; the status item's own
        // screen is the fallback.
        let topology = DisplayCoordinator.shared.topology
        let clicked = topology.display(containing: NSEvent.mouseLocation)
            ?? button.window?.screen.flatMap { topology.display(id: $0.displayID) }
            ?? topology.primary
        MenuNavigation.shared.setDisplay(clicked?.key ?? "")
        log.log(.debug, "Menu opened for \(clicked.map { "\($0.name)#\($0.id)" } ?? "unknown display")")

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
        // Closed with Escape, nothing else became active: hand the keyboard
        // back to the app that had it.
        if activatedForMenu {
            activatedForMenu = false
            NSApp.deactivate()
        }
    }
}
