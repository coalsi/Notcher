//
//  ScreenshotExporter.swift
//  Notcher
//
//  `--export-screenshots <dir>`: renders the running app's own views to PNG for
//  documentation, then exits. A view can draw itself into a bitmap without the
//  Screen Recording permission a real screen capture needs, and the result is
//  the live app with live data rather than a mock-up.
//

import AppKit
import SwiftUI

@MainActor
enum ScreenshotExporter {
    static let flag = "--export-screenshots"

    /// The directory given after the flag, if both are there.
    static func directory(in arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    static func runIfRequested(registry: ModuleRegistry) {
        guard let directory = directory(in: CommandLine.arguments) else { return }

        Task { @MainActor in
            // Give the Claude fetch a chance to land so the notch shows real data.
            for _ in 0..<40 where ClaudeUsageManager.shared.usageData.limits.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
            }
            try? await Task.sleep(for: .seconds(1.5))

            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var written: [String] = []

            // Notch windows: the wide status-bar-level windows the app owns.
            let notches = NSApp.windows
                .filter { $0.isVisible && $0.level == .statusBar && $0.frame.width > 100 }
                .sorted { $0.frame.width > $1.frame.width }
            for (index, window) in notches.enumerated() {
                guard let view = window.contentView else { continue }
                let name = index == 0 ? "notch.png" : "notch-\(index + 1).png"
                if write(view, to: directory.appendingPathComponent(name)) { written.append(name) }
            }

            // Every widget side by side, whether or not they are all switched
            // on, as the main display would draw them.
            let widgets = registry.notchWidgets
            let display = DisplayCoordinator.shared.topology.primary?.key ?? ""
            let combined = DisplayConfig.forDisplay(display).sorted(widgets)
            let wasVisible = Set(combined.filter(\.isVisible).map(\.id))
            combined.forEach { $0.setVisible(true) }          // start their polling
            try? await Task.sleep(for: .seconds(4))
            let preview = NotchHostManager.shared.previewView(widgets: combined, display: display)
            let backdrop = ZStack(alignment: .top) {
                LinearGradient(
                    colors: [Color(red: 0.36, green: 0.47, blue: 0.62), Color(red: 0.55, green: 0.63, blue: 0.74)],
                    startPoint: .top, endPoint: .bottom
                )
                preview.view
            }
            if render(backdrop, size: NSSize(width: preview.size.width + 80, height: preview.size.height + 28),
                      to: directory.appendingPathComponent("notch-all-widgets.png"), dark: false) {
                written.append("notch-all-widgets.png")
            }

            // The same row at every notch size, to check nothing is clipped,
            // and once with a job's Stop button armed. These use stand-in
            // display keys so the real displays' settings are left alone.
            @MainActor func renderPreview(_ name: String, key: String, hovered: String? = nil, armed: String? = nil) {
                let preview = NotchHostManager.shared.previewView(
                    widgets: combined, display: key, hovered: hovered, armed: armed
                )
                let backdrop = ZStack(alignment: .top) {
                    Color(red: 0.42, green: 0.52, blue: 0.66)
                    preview.view
                }
                if render(backdrop, size: NSSize(width: preview.size.width + 40, height: preview.size.height + 16),
                          to: directory.appendingPathComponent(name), dark: false) {
                    written.append(name)
                }
            }
            for size in NotchSize.allCases {
                let key = "preview-\(size.rawValue)"
                DisplayConfig.forDisplay(key).size = size
                renderPreview("notch-size-\(size.rawValue).png", key: key)
            }
            if let job = SystemMonitor.shared.snapshot.jobs.first {
                let stop = "\(MemoryModule.moduleID)/\(MemoryModule.stopControl(job.id))"
                renderPreview("notch-stop-armed.png", key: "preview-large", hovered: stop, armed: stop)
                let open = "\(MemoryModule.moduleID)/\(MemoryModule.openControl(job.id))"
                renderPreview("notch-open-hovered.png", key: "preview-large", hovered: open)
            }
            // Everything optional switched off: no titles, no last row.
            let compact = "preview-compact"
            DisplayConfig.forDisplay(compact).size = .large
            DisplayConfig.forDisplay(compact).showTitles = false
            for module in registry.modules {
                if let memory = module as? MemoryModule {
                    let settings = memory.settings(for: compact)
                    settings.showStop = false
                    settings.showOpen = false
                    settings.showSwapLine = false
                } else if let claude = module as? ClaudeStatsModule {
                    claude.settings(for: compact).showResetTime = false
                } else if let codex = module as? CodexModule {
                    codex.settings(for: compact).showResetTime = false
                }
            }
            renderPreview("notch-compact.png", key: compact)

            let defaults = UserDefaults.standard
            for name in defaults.dictionaryRepresentation().keys where name.hasPrefix("notcher.display.preview-") {
                defaults.removeObject(forKey: name)
            }

            // Self-test of the click path, through the live notch window and
            // without the pointer: one click on a Stop button must arm it and
            // do nothing else. The second, confirming click is never sent.
            if let controller = NotchHostManager.shared.controller(for: display) {
                let found = controller.controls
                print("controls: " + found.map {
                    "\($0.id) [\(Int($0.rect.minX)),\(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height))]"
                }.joined(separator: "  "))
                if let stop = found.first(where: { $0.id.contains("/stop:") }) {
                    let jobsBefore = SystemMonitor.shared.snapshot.jobs.map(\.id)
                    controller.simulateClick(on: stop.id)
                    try? await Task.sleep(for: .milliseconds(400))
                    print("after one click: armed=\(controller.armedControl ?? "none")")
                    if let window = notches.first, let view = window.contentView,
                       write(view, to: directory.appendingPathComponent("notch-live-armed.png")) {
                        written.append("notch-live-armed.png")
                    }
                    try? await Task.sleep(for: .seconds(4.5))
                    await SystemMonitor.shared.refresh()
                    let jobsAfter = SystemMonitor.shared.snapshot.jobs.map(\.id)
                    print("after waiting: armed=\(controller.armedControl ?? "none"), jobs unchanged=\(jobsBefore == jobsAfter)")
                } else {
                    print("no stop control in the live notch")
                }
            }

            combined.filter { !wasVisible.contains($0.id) }.forEach { $0.setVisible(false) }

            // The dock in both styles, with the saved apps. A stand-in with
            // settings of its own: the real dock, if it is on, belongs to the
            // running app, and nothing here goes near Apple's.
            let scratch = UserDefaults.scratchDomain()
            if let scratchDefaults = UserDefaults(suiteName: scratch) {
                let dockSettings = DockSettings(defaults: scratchDefaults)
                dockSettings.pinnedApps = DockSettings().pinnedApps
                let dock = DockModel(settings: dockSettings)
                dock.start()
                // Two samples make a CPU reading.
                try? await Task.sleep(for: .seconds(3))
                for style in DockStyle.allCases {
                    dockSettings.style = style
                    try? await Task.sleep(for: .milliseconds(700))
                    let size = dock.layout.windowSize
                    let backdrop = ZStack(alignment: .bottom) {
                        Color(red: 0.42, green: 0.52, blue: 0.66)
                        DockView(model: dock).frame(width: size.width, height: size.height)
                    }
                    let name = "dock-\(style.rawValue).png"
                    if render(backdrop, size: NSSize(width: size.width + 60, height: size.height + 36),
                              to: directory.appendingPathComponent(name), dark: false) {
                        written.append(name)
                    }
                }
                dock.stop()
                UserDefaults.discardDomain(scratch)
            }

            // Menu pages for the main display, rendered in an offscreen window
            // so AppKit-backed controls (switches, pop-up buttons) draw as they
            // really look.
            let navigation = MenuNavigation.shared
            navigation.setDisplay(display)
            var pages: [(String, MenuPage)] = [("menu.png", .root)]
            for module in registry.modules {
                pages.append(("\(module.id)-settings.png", .module(module.id)))
            }
            pages.append(("app-settings.png", .app))
            for (name, page) in pages {
                navigation.reset()
                if page != .root { navigation.push(page) }
                try? await Task.sleep(for: .milliseconds(400))
                let view = NotcherMenuView(registry: registry)
                    .background(Color(nsColor: .windowBackgroundColor))
                if render(view, size: NSSize(width: MenuMetrics.width, height: MenuMetrics.height),
                          to: directory.appendingPathComponent(name)) {
                    written.append(name)
                }
            }
            navigation.reset()

            // Each module's settings page at full length, since the menu
            // itself only shows the first screenful.
            for module in registry.modules {
                let page = VStack(alignment: .leading, spacing: MenuMetrics.rowSpacing) {
                    module.detailView(for: display)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MenuMetrics.horizontalPadding)
                .padding(.vertical, 14)
                .frame(width: MenuMetrics.width, height: 1150, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
                let name = "\(module.id)-settings-full.png"
                if render(page, size: NSSize(width: MenuMetrics.width, height: 1150),
                          to: directory.appendingPathComponent(name)) {
                    written.append(name)
                }
            }

            FileHandle.standardOutput.write(Data((written.joined(separator: "\n") + "\n").utf8))
            Log.shared.log(.info, "Exported screenshots: \(written.joined(separator: ", "))")
            Log.shared.flush()
            CursorConcealer.shared.stop()
            exit(0)
        }
    }

    private static func render<V: View>(_ view: V, size: NSSize, to url: URL, dark: Bool = true) -> Bool {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        host.display()
        defer { window.orderOut(nil) }
        return write(host, to: url)
    }

    @discardableResult
    private static func write(_ view: NSView, to url: URL) -> Bool {
        view.layoutSubtreeIfNeeded()
        // Always 2x, so images stay sharp on GitHub even when exported from a
        // non-Retina display.
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale),
            pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return false }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
