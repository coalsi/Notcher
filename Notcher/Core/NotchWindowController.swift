//
//  NotchWindowController.swift
//  Notcher
//
//  Borderless always-on-top panel that renders a notch at the top of a display.
//
//  The panel ignores the mouse, so clicks reach whatever it covers — except
//  while the pointer is over one of its controls (see `NotchInteraction`), when
//  it takes the click itself. It is a non-activating panel so that such a click
//  never pulls focus from the app the user is working in.
//
//  Two properties matter for stability:
//
//  1. The SwiftUI hosting controller is built once. Geometry changes flow
//     through `NotchChrome`, an observable the view already watches, so a resize
//     animates in place instead of replacing the view tree. Rebuilding the
//     hosting controller on a size change would flicker.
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
    let interaction: NotchInteraction
    let content: AnyView

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // The ears flare the body into the top edge of the screen.
            CornerShape(corner: .topRight)
                .fill(.black)
                .frame(width: chrome.metrics.earSize, height: chrome.metrics.earSize)

            ZStack {
                NotchBodyShape(bottomCornerRadius: chrome.metrics.bottomCornerRadius)
                    .fill(.black)

                content
            }
            .frame(width: chrome.metrics.width, height: chrome.metrics.height)
            // Backstop: module content can never paint outside the notch body,
            // whatever its intrinsic size turns out to be.
            .clipped()

            CornerShape(corner: .topLeft)
                .fill(.black)
                .frame(width: chrome.metrics.earSize, height: chrome.metrics.earSize)
        }
        .animation(.easeInOut(duration: 0.18), value: chrome.metrics)
        // Controls report where they are in this space, which is the window's.
        .coordinateSpace(name: NotchInteraction.space)
        .onPreferenceChange(NotchControlsKey.self) { [interaction] frames in
            Task { @MainActor in interaction.setControls(frames) }
        }
        .environmentObject(interaction)
    }
}

/// The notch's window. Never key, never main, and every mouse-down goes to
/// `onMouseDown` rather than into the view hierarchy.
private final class NotchPanel: NSPanel {
    /// Called with the click's location in window coordinates (origin bottom left).
    var onMouseDown: ((NSPoint) -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            onMouseDown?(event.locationInWindow)
        case .leftMouseUp:
            break
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
final class NotchWindowController {
    private var window: NotchPanel?
    private let chrome: NotchChrome
    private let interaction = NotchInteraction()
    /// The notch body in screen coordinates, as last applied.
    private var bodyRect: CGRect = .zero

    /// `onControl` is called with a control's id when it is clicked.
    init(content: AnyView, metrics: NotchMetrics, onControl: @escaping (String) -> Void = { _ in }) {
        self.chrome = NotchChrome(metrics: metrics)

        let window = NotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // A panel hides when its app is not active, and a menu bar agent
        // almost never is.
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        // Set after the panel options above: some of them reset the level.
        window.level = .statusBar
        // Passive overlay: never intercepts clicks meant for windows underneath.
        // Switched off only while the pointer is over a control.
        window.ignoresMouseEvents = true
        // While the pointer is over a control the panel is the window under
        // it; let any movement delivered here reach the tracker's monitor.
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false

        let host = NSHostingController(
            rootView: NotchContainer(chrome: chrome, interaction: interaction, content: content)
        )
        host.view.frame.size = NSSize(
            width: metrics.width + metrics.earSize * 2,
            height: metrics.height
        )
        window.contentViewController = host

        self.window = window

        interaction.perform = onControl
        interaction.onControlsChange = { [weak self] in self?.registerRegion() }
        window.onMouseDown = { [weak self] location in self?.handleClick(location) }
    }

    /// The notch shape around `content`, as a plain view. Used to render
    /// documentation images without putting a window on screen.
    static func chromeView(
        content: AnyView,
        metrics: NotchMetrics,
        interaction: NotchInteraction = NotchInteraction()
    ) -> AnyView {
        AnyView(NotchContainer(
            chrome: NotchChrome(metrics: metrics),
            interaction: interaction,
            content: content
        ))
    }

    // MARK: Self-test

    /// The controls currently in this notch, and which one is armed.
    var controls: [NotchControlFrame] { interaction.controls }
    var armedControl: String? { interaction.armed }

    /// Deliver a mouse-down to the middle of a control through the window's
    /// own event path, as a real click would arrive. Used by the self-test,
    /// which must not move the user's pointer.
    @discardableResult
    func simulateClick(on controlID: String) -> Bool {
        guard let window, let control = interaction.controls.first(where: { $0.id == controlID }) else { return false }
        let location = NSPoint(x: control.rect.midX, y: window.frame.height - control.rect.midY)
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return false }
        window.sendEvent(event)
        return true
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

        // Track the pointer over the notch body only. The curved wedges at the
        // top sit outside it and are largely transparent.
        bodyRect = CGRect(
            x: origin.x + metrics.earSize,
            y: origin.y,
            width: metrics.width,
            height: height
        )
        registerRegion()
    }

    /// Tell the pointer tracker where the notch and its controls are.
    private func registerRegion() {
        guard let window, bodyRect != .zero else { return }
        let frame = window.frame

        // Control frames are in the window's top-left coordinates; the tracker
        // works in screen coordinates, where y runs upward.
        let controls = interaction.controls.map { control in
            NotchScreenControl(
                id: control.id,
                isArea: control.kind == .area,
                rect: CGRect(
                    x: frame.minX + control.rect.minX,
                    y: frame.maxY - control.rect.maxY,
                    width: control.rect.width,
                    height: control.rect.height
                )
            )
        }

        CursorConcealer.shared.setNotchRegion(
            bodyRect,
            controls: controls,
            for: self,
            onSeeThrough: { [weak self] seeThrough in self?.setSeeThrough(seeThrough) },
            onHover: { [weak self] control in self?.setHovered(control) }
        )
    }

    /// The pointer moved onto a control, off one, or between two.
    private func setHovered(_ control: String?) {
        Log.shared.log(.debug, "Notch pointer \(control.map { "over control \($0)" } ?? "off its controls")")
        interaction.setHovered(control)
        // Take clicks only while over a control; everywhere else they still
        // fall through to whatever the notch covers.
        window?.ignoresMouseEvents = control == nil
    }

    private func handleClick(_ location: NSPoint) {
        guard let window else { return }
        let point = CGPoint(x: location.x, y: window.frame.height - location.y)
        if let control = interaction.control(at: point) {
            Log.shared.log(.debug, "Notch control clicked: \(control.id)")
        }
        interaction.click(at: point)
    }

    /// How much of the notch remains while it is see-through: enough of a ghost
    /// to show it is still there, faint enough to read what is underneath.
    private static let seeThroughAlpha: CGFloat = 0.1

    /// Fade the whole notch out or back in. Used while the pointer is over it,
    /// so the content it covers can be seen without moving any window.
    private func setSeeThrough(_ seeThrough: Bool) {
        guard let window else { return }
        Log.shared.log(.debug, "Notch \(seeThrough ? "see-through — pointer over it" : "solid again")")
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            window.animator().alphaValue = seeThrough ? Self.seeThroughAlpha : 1
        }
    }

    /// Close and release the window.
    ///
    /// Owners must call this before dropping the controller. There is
    /// deliberately no `deinit` backstop: `deinit` is nonisolated, and reaching
    /// main-actor state from it via `assumeIsolated` crashes if ARC happens to
    /// release the object off the main thread. `NotchHostManager` closes the
    /// window on every path that drops it (no widgets left, suspend, display
    /// removed, termination), so a leak here would require a bug upstream.
    func dismiss() {
        CursorConcealer.shared.removeRegion(for: self)
        window?.orderOut(nil)
        window?.contentViewController = nil
        window?.close()
        window = nil
    }
}
