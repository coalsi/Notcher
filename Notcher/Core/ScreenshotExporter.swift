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
    static func runIfRequested(registry: ModuleRegistry) {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--export-screenshots"), flag + 1 < args.count else { return }
        let directory = URL(fileURLWithPath: args[flag + 1], isDirectory: true)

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
                let name = index == 0 ? "notch-claude.png" : "notch-\(index + 1).png"
                if write(view, to: directory.appendingPathComponent(name)) { written.append(name) }
            }

            // Menu pages, rendered in an offscreen window so AppKit-backed
            // controls (switches, pop-up buttons) draw as they really look.
            let navigation = MenuNavigation.shared
            let pages: [(String, MenuPage)] = [("menu.png", .root)]
                + registry.notchModules.filter(\.isEnabled).prefix(1).map { ("claude-settings.png", .module($0.id)) }
                + [("app-settings.png", .app)]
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

            FileHandle.standardOutput.write(Data((written.joined(separator: "\n") + "\n").utf8))
            Log.shared.log(.info, "Exported screenshots: \(written.joined(separator: ", "))")
            Log.shared.flush()
            CursorConcealer.shared.stop()
            exit(0)
        }
    }

    private static func render<V: View>(_ view: V, size: NSSize, to url: URL) -> Bool {
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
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
