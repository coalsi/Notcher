//
//  RaisedIcon.swift
//  Notcher
//
//  Slim style's hover: the icon under the pointer rises out of the bottom of
//  the screen into full view, up past the top of the dock. The dock itself
//  stays the same height.
//
//  A raised icon reaches past the dock window's top edge, so it's drawn in a
//  small panel of its own, just above the dock. The panel starts exactly where
//  the icon sits in the dock — its lower part below the bottom of the screen,
//  out of sight — and slides up, so the icon appears to rise out of the bezel.
//  While it's up, the dock hides its own copy of that icon.
//
//  The panel is the icon plus a thin margin for its shadow, and it takes
//  clicks: clicking the raised icon opens the app, right-clicking it opens its
//  menu, just like clicking it in the dock.
//

import AppKit
import SwiftUI

@MainActor
final class RaisedIconController {
    /// The pointer moved over, within or off a raised icon.
    var onPointerMoved: (() -> Void)?
    /// A raised icon was right-clicked (or Control-clicked).
    var onContextMenu: ((DockItem) -> Void)?
    /// Mouse button events, for dragging the icon (see DockDragController).
    /// The Bool results say the drag handled the event.
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Bool)?
    var onMouseUp: (() -> Bool)?

    /// Room around the icon for its shadow.
    static let shadowMargin: CGFloat = 10

    private let model: DockModel
    private var entries: [String: Entry] = [:]

    init(model: DockModel) {
        self.model = model
    }

    /// The raised (not sinking) icon whose square contains `point`, in
    /// screen coordinates.
    func raisedItem(containing point: NSPoint) -> String? {
        entries.values.first { $0.isUp && $0.raised.contains(point) }?.item.id
    }

    /// Where a raised icon's top edge is, if it's up.
    func raisedFrame(for id: String) -> NSRect? {
        guard let entry = entries[id], entry.isUp else { return nil }
        return entry.raised
    }

    var raisedIDs: [String] {
        entries.values.filter(\.isUp).map(\.item.id)
    }

    /// Slide `item` up from `lowered` (its place in the dock) to `raised`.
    func raise(_ item: DockItem, from lowered: NSRect, to raised: NSRect) {
        let entry = entries[item.id] ?? makeEntry(for: item)
        entry.lowered = lowered
        entry.raised = raised
        entry.isUp = true
        entry.generation += 1

        if !entry.panel.isVisible {
            entry.panel.setFrame(Self.padded(lowered), display: true)
            entry.panel.orderFrontRegardless()
        }
        model.setRaised(item.id, true)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            entry.panel.animator().setFrame(Self.padded(raised), display: true)
        }
    }

    /// Sink an icon back into the dock, then hand it back to the dock.
    func lower(_ id: String) {
        guard let entry = entries[id], entry.isUp else { return }
        entry.isUp = false
        entry.generation += 1
        let generation = entry.generation

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            entry.panel.animator().setFrame(Self.padded(entry.lowered), display: true)
        }, completionHandler: {
            Task { @MainActor in self.finishLowering(id, generation: generation) }
        })
    }

    /// Make every raised icon invisible without closing it. Used when a drag
    /// starts on one: its window must stay open to keep getting the mouse
    /// events until the button comes up.
    func hideAll() {
        for entry in entries.values { entry.panel.alphaValue = 0 }
    }

    /// Put every icon back in the dock at once, without animating.
    func removeAll() {
        for id in Array(entries.keys) { remove(id) }
    }

    /// The dock moved or changed: put each icon at its new place, or drop it
    /// if it's gone from the dock.
    func reposition(_ frames: (String) -> (lowered: NSRect, raised: NSRect)?) {
        for (id, entry) in entries {
            guard let new = frames(id) else {
                remove(id)
                continue
            }
            entry.lowered = new.lowered
            entry.raised = new.raised
            entry.panel.setFrame(Self.padded(entry.isUp ? new.raised : new.lowered), display: true)
        }
    }

    // MARK: Private

    private func finishLowering(_ id: String, generation: Int) {
        // Raised again while it was sinking: leave it up.
        guard let entry = entries[id], entry.generation == generation else { return }
        remove(id)
    }

    private func remove(_ id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.panel.orderOut(nil)
        entry.panel.contentView = nil
        entry.panel.close()
        model.setRaised(id, false)
    }

    private func makeEntry(for item: DockItem) -> Entry {
        let panel = RaisedPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Over the dock, under the name label.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)

        let view = RaisedIconView(item: item, model: model)
        view.onPointerMoved = { [weak self] in self?.onPointerMoved?() }
        view.onContextMenu = { [weak self] item in self?.onContextMenu?(item) }
        view.onMouseDown = { [weak self] in self?.onMouseDown?() }
        view.onMouseDragged = { [weak self] in self?.onMouseDragged?() ?? false }
        view.onMouseUp = { [weak self] in self?.onMouseUp?() ?? false }
        panel.contentView = view

        let entry = Entry(item: item, panel: panel)
        entries[item.id] = entry
        return entry
    }

    private static func padded(_ rect: NSRect) -> NSRect {
        rect.insetBy(dx: -shadowMargin, dy: -shadowMargin)
    }

    private final class Entry {
        let item: DockItem
        let panel: RaisedPanel
        var lowered: NSRect = .zero
        var raised: NSRect = .zero
        var isUp = false
        /// Bumped on every raise and lower, so a finished sink can tell
        /// whether it was overtaken by a new raise.
        var generation = 0

        init(item: DockItem, panel: RaisedPanel) {
            self.item = item
            self.panel = panel
        }
    }
}

// MARK: - Window and view

private final class RaisedPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One raised icon. Takes every mouse event in its panel.
private final class RaisedIconView: NSView {
    var onPointerMoved: (() -> Void)?
    var onContextMenu: ((DockItem) -> Void)?
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Bool)?
    var onMouseUp: (() -> Bool)?

    private let item: DockItem
    private let model: DockModel
    private let host: NSHostingView<RaisedIconContent>
    private var trackingArea: NSTrackingArea?

    init(item: DockItem, model: DockModel) {
        self.item = item
        self.model = model
        host = NSHostingView(rootView: RaisedIconContent(item: item, model: model))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    /// Whether the event is over the icon itself rather than its shadow margin.
    private func isOverIcon(_ event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        return bounds.insetBy(dx: RaisedIconController.shadowMargin, dy: RaisedIconController.shadowMargin).contains(point)
    }

    override func mouseEntered(with event: NSEvent) { onPointerMoved?() }
    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }
    override func mouseExited(with event: NSEvent) { onPointerMoved?() }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        if event.modifierFlags.contains(.control) {
            onContextMenu?(item)
        } else if isOverIcon(event) {
            model.press(id: item.id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if onMouseDragged?() == true { return }
        model.drag(over: isOverIcon(event) ? item.id : nil)
    }

    override func mouseUp(with event: NSEvent) {
        if onMouseUp?() == true { return }
        model.release(over: isOverIcon(event) ? item.id : nil, modifiers: event.modifierFlags)
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(item)
    }
}

private struct RaisedIconContent: View {
    let item: DockItem
    @ObservedObject var model: DockModel

    var body: some View {
        Image(nsImage: model.icon(for: item))
            .resizable()
            .interpolation(.high)
            .brightness(model.pressed == item.id ? -0.3 : 0)
            .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
            .padding(RaisedIconController.shadowMargin)
            .animation(.easeOut(duration: 0.08), value: model.pressed == item.id)
    }
}
