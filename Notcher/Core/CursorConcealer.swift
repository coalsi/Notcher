//
//  CursorConcealer.swift
//  Notcher
//
//  Hides the pointer while it is underneath one of Notcher's overlays, so the
//  notch and the rounded screen corners occlude it the way a real notch does.
//
//  Two implementation notes worth keeping:
//
//  * `NSCursor.hide()` is the obvious API and does not work here. It only
//    applies while the calling app is active, and a menu bar agent almost never
//    is. `CGDisplayHideCursor` works regardless of activation.
//  * The windows keep `ignoresMouseEvents = true`, so they still never swallow a
//    click. Position comes from a passive event monitor rather than from the
//    windows receiving events themselves.
//
//  Leaving the pointer invisible would be a serious failure, so every path that
//  could strand it — no regions left, sleep, teardown, termination — restores it,
//  and a low-frequency timer re-checks as a backstop.
//

import AppKit
import CoreGraphics

/// An area that should occlude the pointer.
enum ConcealRegion {
    /// A plain rectangle, in screen coordinates.
    case rect(CGRect)
    /// The wedge of a rounded screen corner: inside `frame`, but outside the
    /// corner curve. Prevents hiding the pointer over the transparent part of a
    /// corner overlay, which is most of its square.
    case cornerWedge(frame: CGRect, corner: ScreenCorner)

    func contains(_ point: CGPoint) -> Bool {
        switch self {
        case .rect(let rect):
            return rect.contains(point)

        case .cornerWedge(let frame, let corner):
            guard frame.contains(point) else { return false }

            // Centre of the curve, at the inward corner of the square.
            let radius = min(frame.width, frame.height)
            let centre: CGPoint
            switch corner {
            // Screen coordinates: y increases upward.
            case .topLeft:     centre = CGPoint(x: frame.maxX, y: frame.minY)
            case .topRight:    centre = CGPoint(x: frame.minX, y: frame.minY)
            case .bottomLeft:  centre = CGPoint(x: frame.maxX, y: frame.maxY)
            case .bottomRight: centre = CGPoint(x: frame.minX, y: frame.maxY)
            }

            let dx = point.x - centre.x
            let dy = point.y - centre.y
            // Outside the curve is the part actually painted black. A circular
            // test approximates the continuous corner closely enough at these
            // sizes to be imperceptible.
            return (dx * dx + dy * dy) >= radius * radius
        }
    }
}

@MainActor
final class CursorConcealer {
    static let shared = CursorConcealer()

    private static let enabledKey = "notcher.hidePointerBehindOverlays"

    /// Regions keyed by the object that owns them.
    private var regions: [ObjectIdentifier: ConcealRegion] = [:]
    private var monitors: [Any] = []
    private var backstop: Timer?

    /// Whether the pointer is currently hidden by us. Keeps hide/show balanced —
    /// CGDisplayHideCursor maintains a counter, so unmatched calls would strand
    /// the pointer.
    private var isConcealed = false

    private(set) var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    private init() {}

    // MARK: Lifecycle

    func start() {
        guard monitors.isEmpty else { return }

        // Global sees events destined for other apps — the normal case, since
        // our overlays ignore mouse events. Local covers our own windows being
        // frontmost, e.g. the settings sheet.
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]

        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }) {
            monitors.append(global)
        }

        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.evaluate() }
            return event
        }) {
            monitors.append(local)
        }

        // Catches the cases a move event cannot: an overlay appearing under a
        // stationary pointer, a missed event, a display reconfiguration.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        backstop = timer

        Log.shared.log(.info, "Cursor concealer started (enabled=\(isEnabled))")
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        backstop?.invalidate()
        backstop = nil
        reveal()
    }

    /// Turn the behaviour on or off. Revealing immediately when switched off.
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { reveal() } else { evaluate() }
    }

    // MARK: Regions

    func setRegion(_ region: ConcealRegion, for owner: AnyObject) {
        regions[ObjectIdentifier(owner)] = region
        evaluate()
    }

    func removeRegion(for owner: AnyObject) {
        guard regions.removeValue(forKey: ObjectIdentifier(owner)) != nil else { return }
        evaluate()
    }

    // MARK: Evaluation

    private func evaluate() {
        guard isEnabled, !regions.isEmpty else {
            reveal()
            return
        }

        let point = NSEvent.mouseLocation
        let shouldConceal = regions.values.contains { $0.contains(point) }
        shouldConceal ? conceal() : reveal()
    }

    private func conceal() {
        guard !isConcealed else { return }
        guard CGDisplayHideCursor(CGMainDisplayID()) == .success else {
            Log.shared.log(.warn, "CGDisplayHideCursor failed")
            return
        }
        isConcealed = true
        Log.shared.log(.debug, "Pointer concealed")
    }

    private func reveal() {
        guard isConcealed else { return }
        // Clear the flag first: if the call fails we must not keep believing the
        // pointer is ours to restore.
        isConcealed = false
        _ = CGDisplayShowCursor(CGMainDisplayID())
        Log.shared.log(.debug, "Pointer revealed")
    }
}
