//
//  DockDrag.swift
//  Notcher
//
//  Dragging icons around and off the dock, the way Apple's Dock does it:
//
//  - Press an icon and move a few points: it lifts off and follows the
//    pointer, and a gap opens where it would land.
//  - Over the pinned apps, the gap follows the pointer; let go to drop the
//    icon in it. A running app that isn't pinned gets pinned this way.
//  - Drag a pinned app well clear of the dock and hold it there a moment:
//    "Remove" appears above it. Let go and it shrinks away to nothing. If
//    it's running it stays, with the running apps.
//  - Let go anywhere else and the icon slides back to its place.
//
//  Finder and the Trash don't move, as in Apple's Dock.
//
//  This is the dock's own drag, not a system drag-and-drop: the icon stands
//  for a real app bundle, and a system drag could let another app (Finder) move
//  or copy that bundle when dropped on it.
//

import AppKit

@MainActor
final class DockDragController {
    /// Where the dock sits when showing, in screen coordinates.
    var dockFrame: () -> NSRect? = { nil }
    /// Where an item's icon is on screen right now: raised, or in the dock.
    var startFrame: (String) -> NSRect? = { _ in nil }
    /// Where an item's icon sits in the dock's current layout.
    var homeFrame: (String) -> NSRect? = { _ in nil }
    var showLabel: (_ text: String, _ above: NSRect) -> Void = { _, _ in }
    var hideLabel: () -> Void = {}
    /// A drag began: stop hover effects.
    var onBegin: () -> Void = {}
    /// A drag finished and its icon has landed: hover and auto-hide can carry on.
    var onEnd: () -> Void = {}

    /// From the icon lifting off until it has landed or gone.
    var isDragging: Bool { drag != nil || isLanding }

    /// How far the pointer must move before a press becomes a drag.
    private static let threshold: CGFloat = 4
    /// How long a pinned app must be held clear of the dock before "Remove".
    private static let removeDelay: TimeInterval = 0.35

    private let model: DockModel
    private let floating = FloatingIcon()
    private var pressLocation: NSPoint?
    private var drag: Drag?
    /// Let go, and flying to its place in the dock.
    private var isLanding = false
    /// The last position a drag was updated with.
    private var lastPointer: NSPoint?
    private var removeCheck: Task<Void, Never>?

    private struct Drag {
        let item: DockItem
        let canRemove: Bool
        let canPinHereOnly: Bool
        /// Pointer position within the icon when it was picked up.
        let grab: CGSize
        var clearSince: Date?
        var showsRemove = false
    }

    init(model: DockModel) {
        self.model = model
    }

    // MARK: Mouse

    // Points are in screen coordinates; they default to the pointer's.

    func mouseDown(at pointer: NSPoint = NSEvent.mouseLocation) {
        pressLocation = pointer
    }

    /// Returns true when the drag is moving an icon, so the view should do
    /// nothing else with the event.
    @discardableResult
    func mouseDragged(at pointer: NSPoint = NSEvent.mouseLocation) -> Bool {
        if drag != nil {
            update(pointer)
            return true
        }
        guard !isLanding, let start = pressLocation,
              hypot(pointer.x - start.x, pointer.y - start.y) >= Self.threshold,
              let id = model.pressed,
              let item = model.layout.slot(for: id)?.item,
              item.kind == .app, item.id != DockItem.finder.id
        else { return false }
        begin(item, at: pointer)
        return true
    }

    /// Returns true when it ended a drag.
    @discardableResult
    func mouseUp() -> Bool {
        pressLocation = nil
        guard drag != nil else { return false }
        end()
        return true
    }

    /// Abandon a drag where it stands: the dock is closing or changing
    /// displays under it. The icon goes back where it came from.
    func cancel() {
        pressLocation = nil
        guard isDragging else { return }
        drag = nil
        isLanding = false
        removeCheck?.cancel()
        floating.hide()
        model.setLanding(nil)
        model.cancelDrag()
    }

    // MARK: Drag

    private func begin(_ item: DockItem, at pointer: NSPoint) {
        let size = model.metrics.iconSize
        let frame = startFrame(item.id)
            ?? NSRect(x: pointer.x - size / 2, y: pointer.y - size / 2, width: size, height: size)
        let pinned = model.isPinned(item)
        // Hold the icon by the spot that was pressed, not where the drag got
        // going a few points later, so it stays under the pointer exactly.
        let grabbed = pressLocation ?? pointer
        drag = Drag(
            item: item,
            canRemove: pinned,
            canPinHereOnly: !pinned,
            grab: CGSize(width: grabbed.x - frame.minX, height: grabbed.y - frame.minY)
        )

        onBegin()
        model.press(id: nil)
        model.beginDrag(item)
        floating.show(model.icon(for: item), in: frame)
        update(pointer)
    }

    private func update(_ pointer: NSPoint) {
        guard var drag else { return }
        lastPointer = pointer
        let size = model.metrics.iconSize
        let iconRect = NSRect(x: pointer.x - drag.grab.width, y: pointer.y - drag.grab.height, width: size, height: size)
        floating.move(to: iconRect)

        guard let dock = dockFrame() else { return }
        // Near the dock: from below the screen edge to most of an icon above
        // the dock's top, and a little past its ends.
        let near = NSRect(
            x: dock.minX - 12,
            y: dock.minY - 200,
            width: dock.width + 24,
            height: dock.height + 200 + size * 0.8
        )

        if near.contains(pointer) {
            drag.clearSince = nil
            if drag.showsRemove {
                drag.showsRemove = false
                hideLabel()
            }
            let x = pointer.x - dock.minX
            if !drag.canPinHereOnly || model.isOverPinnedApps(atX: x) {
                model.setDropIndex(model.pinnedInsertionIndex(atX: x))
            } else {
                model.setDropIndex(nil)
            }
        } else {
            // Clear of the dock: the gap closes, and a pinned app can go.
            model.setDropIndex(nil)
            if drag.canRemove {
                if drag.clearSince == nil {
                    drag.clearSince = Date()
                    scheduleRemoveCheck()
                }
                if !drag.showsRemove, let since = drag.clearSince,
                   Date().timeIntervalSince(since) >= Self.removeDelay {
                    drag.showsRemove = true
                }
                if drag.showsRemove { showLabel("Remove", iconRect) }
            }
        }
        self.drag = drag
    }

    /// "Remove" should appear even if the pointer stops moving.
    private func scheduleRemoveCheck() {
        removeCheck?.cancel()
        removeCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.removeDelay + 0.02))
            guard !Task.isCancelled, let self, self.drag != nil else { return }
            self.update(self.lastPointer ?? NSEvent.mouseLocation)
        }
    }

    private func end() {
        guard let drag else { return }
        self.drag = nil
        removeCheck?.cancel()
        hideLabel()
        let item = drag.item

        if let index = model.dropIndex {
            // Land in the gap.
            land(item) { model.placeDragged(item, at: index) }
        } else if drag.showsRemove {
            // Off the dock it goes.
            model.removeFromDock(item)
            floating.vanish()
            Log.shared.log(.info, "Dock: \(item.name) dragged off the dock")
            onEnd()
        } else {
            // Not dropped anywhere: back to its place.
            land(item) { model.cancelDrag() }
        }
    }

    /// Put the icon back in the dock by `change`, then slide the floating copy
    /// to where that leaves it. The dock draws the icon again once it lands.
    private func land(_ item: DockItem, after change: () -> Void) {
        isLanding = true
        model.setLanding(item.id)
        change()
        guard let target = homeFrame(item.id) else { return landed() }
        floating.animate(to: target) { [weak self] in self?.landed() }
    }

    private func landed() {
        // Not if the drag was cancelled while the icon was in the air.
        guard isLanding else { return }
        isLanding = false
        model.setLanding(nil)
        floating.hide()
        onEnd()
    }
}

// MARK: - Floating icon

/// The icon under the pointer while it's dragged. Ignores the mouse.
@MainActor
private final class FloatingIcon {
    private let panel: NSPanel
    private let imageView = NSImageView()
    /// Counts the icons shown, so an old one finishing its exit can't take a
    /// new one with it.
    private var shown = 0

    init() {
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Over the dock and raised icons, under the label.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
            shadow.shadowBlurRadius = 8
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            return shadow
        }()
        panel.contentView = imageView
    }

    func show(_ image: NSImage, in frame: NSRect) {
        shown += 1
        imageView.image = image
        panel.alphaValue = 1
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func move(to frame: NSRect) {
        panel.setFrame(frame, display: true)
    }

    func animate(to frame: NSRect, completion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: {
            Task { @MainActor in completion() }
        })
    }

    /// Shrink away to nothing where it is.
    func vanish() {
        let leaving = shown
        let frame = panel.frame
        let point = NSRect(x: frame.midX, y: frame.midY, width: 0, height: 0)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(point.insetBy(dx: -frame.width * 0.2, dy: -frame.height * 0.2), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                if self.shown == leaving { self.hide() }
            }
        })
    }

    func hide() {
        panel.orderOut(nil)
    }
}
