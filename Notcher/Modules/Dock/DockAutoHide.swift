//
//  DockAutoHide.swift
//  Notcher
//
//  Decides when the dock is on screen, and which display it is on.
//
//  With auto-hide on, the dock slides down out of sight once the pointer leaves
//  it, and slides back up when the pointer is pushed against the bottom edge of
//  the screen under where the dock lives. Maximized windows then get the whole
//  screen, the same as with Apple's Dock set to hide.
//
//  With several displays, resting the pointer against the bottom of another
//  display the dock is switched on for moves it there — again like Apple's
//  Dock — with auto-hide on or off.
//

import AppKit

@MainActor
final class DockAutoHide {
    /// How long the pointer must be away before the dock slides down, so a
    /// small overshoot past its edge doesn't make it flicker.
    private static let hideDelay: Duration = .milliseconds(350)
    /// When it first appears the dock stays up briefly, so it's clear it's there.
    private static let launchDelay: Duration = .seconds(1.5)
    /// How long the pointer must rest at the bottom of another display before
    /// the dock moves there, so brushing the edge doesn't drag it across.
    private static let moveDelay: Duration = .milliseconds(250)
    /// How far beyond the dock's ends the bottom edge still reveals it.
    private static let revealReach: CGFloat = 40
    /// How far outside the dock the pointer can wander before it counts as gone.
    private static let keepMargin: CGFloat = 10

    var isEnabled = true {
        didSet {
            guard oldValue != isEnabled, isRunning else { return }
            updateTracking()
            if isEnabled {
                evaluate()
            } else {
                cancelHide()
                setRevealed(true)
            }
        }
    }

    private(set) var isRevealed = true

    /// The display the dock is on.
    var currentDisplay: () -> DisplaySnapshot? = { nil }
    /// Every display the dock may be on.
    var displays: () -> [DisplaySnapshot] = { [] }
    /// Where the dock sits on a display when it's showing, in screen coordinates.
    var revealedFrame: (DisplaySnapshot) -> NSRect? = { _ in nil }
    /// True while the dock is in use in a way that must not be interrupted:
    /// a click in progress, a menu open, a file dragged over it.
    var isBusy: () -> Bool = { false }
    /// Called when the dock should slide up (true) or down (false).
    var onChange: ((Bool) -> Void)?
    /// Called when the dock should move to another display. It arrives there
    /// showing.
    var onMove: ((DisplaySnapshot) -> Void)?

    private var isRunning = false
    private var tracking: UUID?
    private var hideTask: Task<Void, Never>?
    private var moveTask: Task<Void, Never>?
    private var moveTarget: CGDirectDisplayID?

    /// Begin following the pointer. The dock starts out showing.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        isRevealed = true
        updateTracking()
        if isEnabled { scheduleHide(after: Self.launchDelay) }
    }

    func stop() {
        isRunning = false
        updateTracking()
        cancelHide()
        cancelMove()
    }

    /// The displays the dock may be on changed.
    func displaysChanged() {
        updateTracking()
    }

    /// The pointer is followed only while there is something it could do:
    /// with auto-hide off and one display, the dock never goes anywhere.
    private func updateTracking() {
        let needed = isRunning && (isEnabled || displays().count > 1)
        if needed, tracking == nil {
            tracking = PointerTracker.shared.subscribe { [weak self] in self?.evaluate() }
        } else if !needed, let token = tracking {
            PointerTracker.shared.unsubscribe(token)
            tracking = nil
        }
    }

    /// Look at where the pointer is and show, hide or move the dock.
    func evaluate() {
        guard isRunning, let current = currentDisplay() else { return }
        let pointer = NSEvent.mouseLocation

        // At the bottom of another display, under where the dock would sit?
        // (Not mid-drag: dragging an icon low shouldn't carry the dock away.)
        if !isBusy(), let other = displayAtBottomEdge(pointer), other.id != current.id,
           let target = revealedFrame(other), Self.isUnder(target, pointer) {
            scheduleMove(to: other)
            return
        }
        cancelMove()

        guard isEnabled, let frame = revealedFrame(current) else { return }

        if isRevealed {
            if Self.isOn(frame, pointer) || isBusy() {
                cancelHide()
            } else if hideTask == nil {
                scheduleHide(after: Self.hideDelay)
            }
        } else if Self.isAtBottomEdge(of: current.frame, pointer, screens: Self.screens),
                  Self.isUnder(frame, pointer) {
            cancelHide()
            setRevealed(true)
        }
    }

    // MARK: Where the pointer is

    private static var screens: [CGRect] { NSScreen.screens.map(\.frame) }

    /// Against the bottom edge of the display at `frame`: in its lowest rows.
    /// A display's top row reports its `maxY`, so with another display
    /// directly underneath, the row at exactly `minY` is that one's.
    static func isAtBottomEdge(of frame: CGRect, _ point: CGPoint, screens: [CGRect]) -> Bool {
        guard point.x >= frame.minX, point.x < frame.maxX,
              point.y >= frame.minY, point.y <= frame.minY + 2 else { return false }
        guard point.y == frame.minY else { return true }
        return !screens.contains { $0.maxY == frame.minY && point.x >= $0.minX && point.x < $0.maxX }
    }

    /// Level with the dock, give or take `revealReach` either side.
    private static func isUnder(_ frame: NSRect, _ point: NSPoint) -> Bool {
        point.x >= frame.minX - revealReach && point.x <= frame.maxX + revealReach
    }

    /// On the dock, or close enough to count.
    private static func isOn(_ frame: NSRect, _ point: NSPoint) -> Bool {
        frame.insetBy(dx: -keepMargin, dy: -keepMargin).contains(point)
    }

    private func displayAtBottomEdge(_ point: NSPoint) -> DisplaySnapshot? {
        let screens = Self.screens
        return displays().first { Self.isAtBottomEdge(of: $0.frame, point, screens: screens) }
    }

    // MARK: Moving between displays

    private func scheduleMove(to display: DisplaySnapshot) {
        guard moveTarget != display.id else { return }
        moveTask?.cancel()
        moveTarget = display.id
        moveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.moveDelay)
            guard !Task.isCancelled, let self else { return }
            self.moveTarget = nil
            self.moveTask = nil
            // Still resting at the bottom of that display?
            guard let still = self.displayAtBottomEdge(NSEvent.mouseLocation), still.id == display.id else { return }
            self.cancelHide()
            self.isRevealed = true
            self.onMove?(still)
        }
    }

    private func cancelMove() {
        moveTask?.cancel()
        moveTask = nil
        moveTarget = nil
    }

    // MARK: Hiding

    private func scheduleHide(after delay: Duration) {
        cancelHide()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.hideTask = nil
            // The pointer may have come back, or auto-hide been switched off,
            // while we waited.
            guard self.isEnabled, !self.isBusy() else { return }
            if let display = self.currentDisplay(), let frame = self.revealedFrame(display),
               Self.isOn(frame, NSEvent.mouseLocation) {
                return
            }
            self.setRevealed(false)
        }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    private func setRevealed(_ revealed: Bool) {
        guard isRevealed != revealed else { return }
        isRevealed = revealed
        onChange?(revealed)
    }
}
