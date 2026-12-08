//
//  DockWindowController.swift
//  Notcher
//
//  The dock's window, its pointer handling, the name label that appears over
//  an icon, and the right-click menus.
//
//  The window is a non-activating panel at the Dock's own window level, so
//  clicking it never steals focus from the app you're in. SwiftUI never sees
//  the mouse: `DockContainerView` takes every event and asks `DockLayout` what
//  is under the pointer. (A SwiftUI button in a window that never becomes key
//  spends its first click activating the window — the notch handles clicks the
//  same way for the same reason.)
//
//  There is one dock. `show(on:)` is told which displays it may be on; it sits
//  on the one it was last moved to, and moves — like Apple's Dock — when the
//  pointer rests against the bottom of another.
//
//  Out of sight means off the screen: once the dock has slid away its window
//  is taken down, and put back up to slide in again.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class DockWindowController {
    /// "Dock Settings…" was chosen from a right-click menu.
    var onOpenSettings: (() -> Void)?

    private let model: DockModel
    private let panel: DockPanel
    private let container: DockContainerView
    private let label = DockLabelController()
    private let autoHide = DockAutoHide()
    private let raisedIcons: RaisedIconController
    private let drags: DockDragController
    private var menuOpen = false
    private var cancellables: Set<AnyCancellable> = []

    /// The connected displays the dock is switched on for.
    private var allowed: [DisplaySnapshot] = []
    /// The one it is on.
    private var display: DisplaySnapshot?
    private var isShowing = false
    /// Sinking out of one display on its way to another.
    private var isMoving = false
    /// The displays are asleep: the dock stays as it is, unwatched.
    var isAsleep = false {
        didSet { if oldValue != isAsleep { updateWatching() } }
    }

    init(model: DockModel) {
        self.model = model

        panel = DockPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        // On every Space, still during Mission Control, out of ⌘-` cycling.
        // No .fullScreenAuxiliary: a full-screen app gets the whole screen.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Set last: some panel options reset the level.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))

        container = DockContainerView(model: model)
        panel.contentView = container
        raisedIcons = RaisedIconController(model: model)
        drags = DockDragController(model: model)

        container.onContextMenu = { [weak self] item, point in
            self?.showMenu(for: item, at: point)
        }
        container.onPointerMoved = { [weak self] in self?.updateHover() }
        raisedIcons.onPointerMoved = { [weak self] in self?.updateHover() }
        raisedIcons.onContextMenu = { [weak self] item in self?.showMenu(for: item, at: .zero) }

        // Dragging icons, from the dock or a raised icon.
        container.onMouseDown = { [weak self] in self?.drags.mouseDown() }
        container.onMouseDragged = { [weak self] in self?.drags.mouseDragged() ?? false }
        container.onMouseUp = { [weak self] in self?.drags.mouseUp() ?? false }
        raisedIcons.onMouseDown = { [weak self] in self?.drags.mouseDown() }
        raisedIcons.onMouseDragged = { [weak self] in self?.drags.mouseDragged() ?? false }
        raisedIcons.onMouseUp = { [weak self] in self?.drags.mouseUp() ?? false }

        drags.dockFrame = { [weak self] in
            guard let self else { return nil }
            return self.frame(for: self.model.layout)
        }
        drags.startFrame = { [weak self] id in
            guard let self else { return nil }
            return self.raisedIcons.raisedFrame(for: id) ?? self.slotFrame(for: id)
        }
        drags.homeFrame = { [weak self] id in self?.slotFrame(for: id) }
        drags.showLabel = { [weak self] text, rect in
            self?.label.show(text, centerX: rect.midX, bottomY: rect.maxY + 6)
        }
        drags.hideLabel = { [weak self] in self?.label.hide() }
        drags.onBegin = { [weak self] in
            guard let self else { return }
            // Keep a raised icon's window open (it's receiving the drag), just
            // out of sight.
            self.raisedIcons.hideAll()
            self.label.hide()
            self.model.hover(id: nil)
        }
        drags.onEnd = { [weak self] in
            guard let self else { return }
            self.raisedIcons.removeAll()
            self.updateHover()
            self.autoHide.evaluate()
        }

        container.onDragChanged = { [weak self] in self?.autoHide.evaluate() }

        autoHide.currentDisplay = { [weak self] in self?.display }
        autoHide.displays = { [weak self] in self?.allowed ?? [] }
        autoHide.revealedFrame = { [weak self] display in
            guard let self else { return nil }
            return self.frame(for: self.model.layout, on: display)
        }
        autoHide.isBusy = { [weak self] in
            guard let self else { return false }
            // A raised icon pokes out above the dock; being on it counts as
            // being on the dock. So does dragging a file over it.
            return self.menuOpen || self.isMoving
                || self.model.pressed != nil || self.model.pressedInfo != nil
                || self.container.isDragTarget || self.drags.isDragging
                || self.raisedIcons.raisedItem(containing: NSEvent.mouseLocation) != nil
        }
        autoHide.onChange = { [weak self] revealed in self?.slide(revealed: revealed) }
        autoHide.onMove = { [weak self] display in self?.move(to: display) }

        // @Published emits before the value changes, so use the value passed in.
        model.settings.$autoHide
            .sink { [weak self] enabled in self?.autoHide.isEnabled = enabled }
            .store(in: &cancellables)
        model.$layout
            .sink { [weak self] layout in
                self?.place(layout, animated: true)
                self?.layoutChanged(to: layout)
            }
            .store(in: &cancellables)
        model.$hovered
            .sink { [weak self] id in self?.hoverChanged(to: id) }
            .store(in: &cancellables)
    }

    /// Put the dock on one of `displays`: the connected displays it is switched
    /// on for. Called again whenever they change; does nothing when nothing did.
    func show(on displays: [DisplaySnapshot]) {
        allowed = displays
        autoHide.displaysChanged()
        // Mid-move the dock is between displays; it settles when it arrives.
        guard !isMoving else { return }

        let previous = display
        display = preferredDisplay()
        guard display != nil else {
            close()
            return
        }

        if !isShowing {
            isShowing = true
            autoHide.start()
            place(model.layout, animated: false)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            updateWatching()
        } else if display != previous {
            // Its display changed size, moved, or went away.
            clearPointer()
            place(model.layout, animated: false)
        }
    }

    func close() {
        guard isShowing else { return }
        isShowing = false
        autoHide.stop()
        clearPointer()
        panel.orderOut(nil)
        updateWatching()
    }

    /// The readings in the dock are kept up only while it can be seen.
    private func updateWatching() {
        model.isOnScreen = isShowing && autoHide.isRevealed && !isAsleep
    }

    /// Forget anything the pointer was doing, dragging included, and what it
    /// raised.
    private func clearPointer() {
        drags.cancel()
        model.clearPointer()
        raisedIcons.removeAll()
        label.hide()
    }

    // MARK: Placement

    /// The display the dock belongs on: the one it was last moved to. Until it
    /// has been moved, or while that display is unplugged or switched off, the
    /// main display, or failing that any it is allowed on. The choice itself is
    /// kept, so the dock goes back when its display does.
    private func preferredDisplay() -> DisplaySnapshot? {
        if let key = model.settings.display, let chosen = allowed.first(where: { $0.key == key }) {
            return chosen
        }
        let main = CGMainDisplayID()
        return allowed.first { $0.id == main } ?? allowed.first
    }

    /// Where the dock sits when it is showing: centred on the bottom edge of
    /// `target`, or of its own display.
    private func frame(for layout: DockLayout, on target: DisplaySnapshot? = nil) -> NSRect? {
        guard let display = target ?? display else { return nil }
        let size = layout.windowSize
        return NSRect(
            x: (display.frame.midX - size.width / 2).rounded(),
            y: display.frame.minY,
            width: size.width,
            height: size.height
        )
    }

    /// Where the dock slides away to and back from: just below the bottom of
    /// its display. With another display underneath, that would be on it — so
    /// there the dock stays where it is and fades instead.
    private func away(for layout: DockLayout) -> (frame: NSRect, alpha: CGFloat)? {
        guard let shown = frame(for: layout) else { return nil }
        let below = shown.offsetBy(dx: 0, dy: -shown.height)
        let isClear = !NSScreen.screens.contains { $0.frame.intersects(below) }
        return isClear ? (below, 1) : (shown, 0)
    }

    private func place(_ layout: DockLayout, animated: Bool) {
        guard !isMoving, let frame = frame(for: layout) else { return }

        guard autoHide.isRevealed else {
            // Out of sight: be where it will come back from.
            if let away = away(for: layout) { rest(at: away) }
            return
        }
        guard panel.frame != frame else { return }

        if animated && panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func rest(at away: (frame: NSRect, alpha: CGFloat)) {
        panel.setFrame(away.frame, display: false)
        panel.alphaValue = away.alpha
    }

    /// Slide up quickly when called for; sink away a little more gently.
    private func slide(revealed: Bool) {
        if !revealed { model.clearPointer() }
        updateWatching()
        guard let shown = frame(for: model.layout), let away = away(for: model.layout) else { return }

        if revealed, !panel.isVisible {
            rest(at: away)
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = revealed ? 0.2 : 0.28
            context.timingFunction = CAMediaTimingFunction(name: revealed ? .easeOut : .easeIn)
            panel.animator().setFrame(revealed ? shown : away.frame, display: true)
            panel.animator().alphaValue = revealed ? 1 : away.alpha
        }, completionHandler: {
            Task { @MainActor in self.leaveScreenIfHidden() }
        })
    }

    /// A dock that has finished sliding away is taken off the screen, so it
    /// can never sit — or take clicks — anywhere it should not be.
    private func leaveScreenIfHidden() {
        guard isShowing, !isMoving, !autoHide.isRevealed else { return }
        panel.orderOut(nil)
    }

    /// Sink out of the current display, then rise on `target`.
    private func move(to target: DisplaySnapshot) {
        guard isShowing, !isMoving, target.id != display?.id else { return }
        isMoving = true
        model.settings.display = target.key
        clearPointer()

        let leaving = away(for: model.layout)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            if let leaving {
                panel.animator().setFrame(leaving.frame, display: true)
                panel.animator().alphaValue = leaving.alpha
            }
        }, completionHandler: {
            Task { @MainActor in self.arrive() }
        })
    }

    /// The second half of a move: appear below the new display and rise.
    private func arrive() {
        isMoving = false
        // The displays may have changed while the dock sank.
        display = preferredDisplay()
        guard isShowing, let display else { return }
        if let start = away(for: model.layout) { rest(at: start) }
        slide(revealed: true)
        Log.shared.log(.info, "Dock: moved to \(display.name.isEmpty ? "display \(display.id)" : display.name)")
    }

    // MARK: Hover

    /// Work out what's under the pointer from where it is on screen. The dock
    /// window and a raised icon's window both report moves here, so sliding
    /// from an icon in the dock up onto its raised copy keeps it raised.
    private func updateHover() {
        guard !drags.isDragging else { return }
        let pointer = NSEvent.mouseLocation
        if let id = raisedIcons.raisedItem(containing: pointer) {
            model.hover(id: id)
            return
        }
        let dock = panel.frame
        if dock.contains(pointer) {
            model.hover(at: CGPoint(x: pointer.x - dock.minX, y: dock.maxY - pointer.y))
        } else {
            model.hover(at: nil)
        }
    }

    private func hoverChanged(to id: String?) {
        // While an icon is being dragged the drag owns the raised icons and
        // the label.
        guard !drags.isDragging else { return }
        if model.layout.metrics.style == .slim {
            for raised in raisedIcons.raisedIDs where raised != id {
                raisedIcons.lower(raised)
            }
            if let id, autoHide.isRevealed,
               let slot = model.layout.slot(for: id),
               let frames = raisedFrames(for: slot, in: model.layout) {
                raisedIcons.raise(slot.item, from: frames.lowered, to: frames.raised)
            }
        }
        updateLabel(for: id)
    }

    /// An icon's square where it sits in the dock (partly below the screen in
    /// Slim) and where it rises to, in screen coordinates.
    private func raisedFrames(for slot: DockLayout.Slot, in layout: DockLayout) -> (lowered: NSRect, raised: NSRect)? {
        guard let dock = frame(for: layout) else { return nil }
        let m = layout.metrics
        let x = dock.minX + slot.rect.minX
        let lowered = NSRect(x: x, y: dock.maxY - slot.rect.maxY, width: m.iconSize, height: m.iconSize)
        let raised = NSRect(x: x, y: dock.minY + m.raisedBottomInset, width: m.iconSize, height: m.iconSize)
        return (lowered, raised)
    }

    /// An item's icon square in the dock, in screen coordinates (in Slim,
    /// partly below the screen edge).
    private func slotFrame(for id: String) -> NSRect? {
        guard let slot = model.layout.slot(for: id),
              let dock = frame(for: model.layout) else { return nil }
        return NSRect(x: dock.minX + slot.rect.minX, y: dock.maxY - slot.rect.maxY,
                      width: slot.rect.width, height: slot.rect.height)
    }

    private func layoutChanged(to layout: DockLayout) {
        // Mid-drag, a raised icon's window may be the one receiving the drag;
        // leave them all be until it ends.
        guard !drags.isDragging else { return }
        guard layout.metrics.style == .slim else {
            raisedIcons.removeAll()
            return
        }
        raisedIcons.reposition { id in
            layout.slot(for: id).flatMap { self.raisedFrames(for: $0, in: layout) }
        }
    }

    // MARK: Name label

    private func updateLabel(for id: String?) {
        // Positioned from where the dock settles, not where it is mid-slide.
        guard let id, let slot = model.layout.slot(for: id),
              autoHide.isRevealed, let frame = frame(for: model.layout) else {
            label.hide()
            return
        }
        // Above the raised icon in Slim, above the dock in Full.
        let top = model.layout.metrics.style == .slim
            ? frame.minY + model.layout.metrics.raisedBottomInset + model.layout.metrics.iconSize
            : frame.maxY
        label.show(
            slot.item.name,
            centerX: frame.minX + slot.rect.midX,
            bottomY: top + 6
        )
    }

    // MARK: Menus
    //
    // What can be done to the thing that was clicked, then one way into the
    // dock's settings. The settings themselves live in Notcher's menu only.

    private func showMenu(for item: DockItem?, at point: NSPoint) {
        // A raised icon stays up while its menu is open; the menu opens above it.
        let raisedOverhang = item.flatMap { raisedIcons.raisedFrame(for: $0.id) } != nil
            ? model.layout.metrics.raisedOverhang : 0
        if raisedOverhang > 0 {
            model.press(id: nil)
            label.hide()
        } else {
            model.clearPointer()
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        if let item {
            switch item.kind {
            case .app:
                addAppItems(for: item, to: menu)
                menu.addItem(.separator())
            case .trash:
                menu.addItem(ActionMenuItem("Open") { [model] in model.open(item) })
                menu.addItem(.separator())
            case .placeholder:
                break
            }
        }
        // After the menu has closed: opening Notcher's menu from inside this
        // one's tracking loop would have the two fight over the mouse.
        menu.addItem(ActionMenuItem("Dock Settings…") { [weak self] in
            Task { @MainActor in self?.onOpenSettings?() }
        })

        // Open above the icon (or the pointer), the way the Dock's menus do.
        // The container is flipped, so a negative y is above the dock.
        let x = item.flatMap { model.layout.slot(for: $0.id)?.rect.minX } ?? point.x
        // Keep the dock up while the menu is open (popUp returns when it closes).
        menuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: -menu.size.height - 8 - raisedOverhang), in: container)
        menuOpen = false

        updateHover()
        updateLabel(for: model.hovered)
        autoHide.evaluate()
    }

    private func addAppItems(for item: DockItem, to menu: NSMenu) {
        let app = model.runningApp(for: item)

        if app == nil {
            menu.addItem(ActionMenuItem("Open") { [model] in model.open(item) })
        }
        menu.addItem(ActionMenuItem("Show in Finder") { [model] in model.revealInFinder(item) })

        // Pinned apps can be removed (except Finder, as in Apple's Dock);
        // running apps that aren't pinned can be kept.
        if model.isPinned(item) {
            if item.id != DockItem.finder.id {
                menu.addItem(ActionMenuItem("Remove from Dock") { [model] in model.removeFromDock(item) })
            }
        } else {
            menu.addItem(ActionMenuItem("Keep in Dock") { [model] in model.keepInDock(item) })
        }

        guard let app else { return }
        menu.addItem(.separator())
        if app.isHidden {
            menu.addItem(ActionMenuItem("Show") { app.unhide() })
        } else {
            menu.addItem(ActionMenuItem("Hide") { app.hide() })
        }

        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Quit") { [weak app] in
            guard let app, !app.terminate() else { return }
            Log.shared.log(.warn, "Dock: \(app.localizedName ?? "an app") refused to quit")
        })
        // Ends the app immediately; unsaved work in it is lost.
        menu.addItem(ActionMenuItem("Force Quit") { [weak app] in
            guard let app, !app.forceTerminate() else { return }
            Log.shared.log(.warn, "Dock: could not force \(app.localizedName ?? "an app") to quit")
        })
    }
}

// MARK: - Window

/// Never key or main: the dock is clicked, never typed into.
private final class DockPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI dock and takes every mouse event for it.
private final class DockContainerView: NSView {
    var onContextMenu: ((DockItem?, NSPoint) -> Void)?
    var onPointerMoved: (() -> Void)?
    /// Mouse button events, for dragging icons (see DockDragController). The
    /// Bool results say the drag handled the event.
    var onMouseDown: (() -> Void)?
    var onMouseDragged: (() -> Bool)?
    var onMouseUp: (() -> Bool)?
    /// A drag from another app entered or left the dock.
    var onDragChanged: (() -> Void)?
    /// Something is being dragged over the dock right now.
    private(set) var isDragTarget = false

    private let model: DockModel
    private let host: NSHostingView<DockView>
    private var trackingArea: NSTrackingArea?

    init(model: DockModel) {
        self.model = model
        host = NSHostingView(rootView: DockView(model: model))
        super.init(frame: .zero)

        // The window sizes the view, never the other way round.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)

        registerForDraggedTypes([.fileURL])
    }

    // MARK: Drag and drop from other apps
    //
    // As in Apple's Dock: apps dragged onto the dock are pinned where they're
    // dropped, with a gap opening there while dragging. Anything dropped on
    // the Trash — apps included — goes in the Trash. Other files dropped on
    // an app open in it. The app or Trash under the pointer is highlighted.
    //
    // (Dragging the dock's own icons is DockDragController, not this.)

    private func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
    }

    /// What dropping here would do, and showing it.
    private func updateDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        if !isDragTarget {
            isDragTarget = true
            onDragChanged?()
        }
        let urls = draggedURLs(info)
        let point = convert(info.draggingLocation, from: nil)
        let target = model.layout.item(at: point)
        guard !urls.isEmpty else {
            model.setDropIndex(nil)
            model.setDropTarget(nil)
            return []
        }

        if target?.kind == .trash {
            model.setDropIndex(nil)
            model.setDropTarget(target?.id)
            return .delete
        }

        if urls.allSatisfy({ $0.pathExtension == "app" }) {
            model.setDropTarget(nil)
            model.setDropIndex(model.pinnedInsertionIndex(atX: point.x))
            return .copy
        }

        model.setDropIndex(nil)
        if let target, target.kind == .app {
            model.setDropTarget(target.id)
            return .copy
        }
        model.setDropTarget(nil)
        return []
    }

    private func endDrop() {
        model.setDropIndex(nil)
        model.setDropTarget(nil)
        isDragTarget = false
        onDragChanged?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { endDrop() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { endDrop() }
        let urls = draggedURLs(sender)
        guard !urls.isEmpty else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        let target = model.layout.item(at: point)

        if let target, target.kind == .trash {
            model.drop(urls, on: target)
            return true
        }
        if let index = model.dropIndex {
            model.addApps(urls, at: index)
            return true
        }
        if let target {
            model.drop(urls, on: target)
            return true
        }
        return false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Top-left origin, matching SwiftUI and `DockLayout`.
    override var isFlipped: Bool { true }

    /// Every click lands here, never inside the hosting view.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    /// The first click acts, even though Notcher is never the active app.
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

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    // The controller works out what's hovered from the pointer's place on
    // screen, since a raised icon sits outside this view.
    override func mouseEntered(with event: NSEvent) { onPointerMoved?() }
    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }
    override func mouseExited(with event: NSEvent) { onPointerMoved?() }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        let point = location(of: event)
        if event.modifierFlags.contains(.control) {
            onContextMenu?(model.layout.item(at: point), point)
        } else if let column = model.layout.infoColumn(at: point) {
            model.pressInfo(column)
        } else {
            model.press(at: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if onMouseDragged?() == true { return }
        let point = location(of: event)
        if let pressed = model.pressedInfo {
            if model.layout.infoColumn(at: point) != pressed { model.pressInfo(nil) }
        } else {
            model.drag(at: point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if onMouseUp?() == true { return }
        let point = location(of: event)
        if model.pressedInfo != nil {
            model.releaseInfo(over: model.layout.infoColumn(at: point))
        } else {
            model.release(at: point, modifiers: event.modifierFlags)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = location(of: event)
        onContextMenu?(model.layout.item(at: point), point)
    }
}

// MARK: - Name label

/// The app name shown above a hovered icon, in a small panel of its own that
/// ignores the mouse, so it can never block a click.
@MainActor
private final class DockLabelController {
    private let panel: NSPanel
    private let host: NSHostingView<DockLabelView>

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
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Above raised icons (dock level + 1) and a dragged icon (+ 2).
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 3)

        host = NSHostingView(rootView: DockLabelView(text: ""))
        // Intrinsic size only, so `fittingSize` measures the text; the panel's
        // frame is still set by `show`, never by the view.
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
    }

    func show(_ text: String, centerX: CGFloat, bottomY: CGFloat) {
        host.rootView = DockLabelView(text: text)
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let size = NSSize(width: ceil(fitted.width), height: ceil(fitted.height))
        panel.setFrame(
            NSRect(x: (centerX - size.width / 2).rounded(), y: bottomY, width: size.width, height: size.height),
            display: true
        )
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel.orderOut(nil)
    }
}

private struct DockLabelView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )
            .fixedSize()
    }
}

// MARK: - Menu items

/// A menu item that runs a closure.
private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }
}
