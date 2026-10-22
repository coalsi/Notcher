//
//  NotchWindowController.swift
//  Notcher
//
//  Borderless always-on-top window that renders a notch at the top of a display.
//
//  Two properties matter for stability:
//
//  1. The SwiftUI hosting controller is built once. Geometry changes flow
//     through `NotchChrome`, an observable the view already watches, so a resize
//     animates in place instead of replacing the view tree. Rebuilding the
//     hosting controller on every size change was a visible flicker source in
//     the previous version.
//
//  2. `dismiss()` genuinely closes and releases the window. The window is
//     created with `isReleasedWhenClosed = false`, so dropping the reference
//     without closing would leak it.
//

import AppKit
import SwiftUI

/// Observable geometry container. The notch view reads this, so updating it
/// resizes the rendered shape without touching the view hierarchy.
@MainActor
final class NotchChrome: ObservableObject {
    @Published var metrics: NotchMetrics

    init(metrics: NotchMetrics) {
        self.metrics = metrics
    }
}

/// The notch chrome plus its module-supplied content.
private struct NotchContainer: View {
    @ObservedObject var chrome: NotchChrome
    let content: AnyView

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            NotchEarShape(isLeftSide: true)
                .fill(.black)
                .frame(width: chrome.metrics.earSize, height: chrome.metrics.earSize)

            ZStack {
                NotchLiquidShape(bottomCornerRadius: chrome.metrics.bottomCornerRadius)
                    .fill(.black)

                content
            }
            .frame(width: chrome.metrics.width, height: chrome.metrics.height)
            // Backstop: module content can never paint outside the notch body,
            // whatever its intrinsic size turns out to be.
            .clipped()

            NotchEarShape(isLeftSide: false)
                .fill(.black)
                .frame(width: chrome.metrics.earSize, height: chrome.metrics.earSize)
        }
        .animation(.easeInOut(duration: 0.18), value: chrome.metrics)
    }
}

@MainActor
final class NotchWindowController {
    private var window: NSWindow?
    private let chrome: NotchChrome

    init(content: AnyView, metrics: NotchMetrics) {
        self.chrome = NotchChrome(metrics: metrics)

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
        // Passive overlay: never intercepts clicks meant for windows underneath.
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false

        let host = NSHostingController(rootView: NotchContainer(chrome: chrome, content: content))
        host.view.frame.size = NSSize(
            width: metrics.width + metrics.earSize * 2,
            height: metrics.height
        )
        window.contentViewController = host

        self.window = window
    }

    /// Show the window without stealing focus from the user's active app.
    func present() {
        window?.orderFrontRegardless()
    }

    /// Apply geometry and position for a display, in place.
    func apply(metrics: NotchMetrics, on display: DisplaySnapshot) {
        guard let window else { return }

        chrome.metrics = metrics

        let width = metrics.width + metrics.earSize * 2
        let height = metrics.height
        let frame = display.frame

        // Centred horizontally, flush with the top edge of that display.
        let origin = NSPoint(
            x: frame.origin.x + (frame.width - width) / 2,
            y: frame.maxY - height
        )

        window.setFrame(
            NSRect(origin: origin, size: NSSize(width: width, height: height)),
            display: true
        )

        // Conceal the pointer over the notch body only. The ear wedges sit
        // outside it and are largely transparent, so hiding there would blank
        // the pointer over visibly empty screen.
        let body = CGRect(
            x: origin.x + metrics.earSize,
            y: origin.y,
            width: metrics.width,
            height: height
        )
        CursorConcealer.shared.setRegion(.rect(body), for: self)
    }

    /// Close and release the window.
    ///
    /// Owners must call this before dropping the controller. There is
    /// deliberately no `deinit` backstop: `deinit` is nonisolated, and reaching
    /// main-actor state from it via `assumeIsolated` crashes if ARC happens to
    /// release the object off the main thread. `NotchModule` closes the window
    /// on every path that drops it (disable, suspend, display removed,
    /// termination), so a leak here would require a bug upstream.
    func dismiss() {
        CursorConcealer.shared.removeRegion(for: self)
        window?.orderOut(nil)
        window?.contentViewController = nil
        window?.close()
        window = nil
    }
}
