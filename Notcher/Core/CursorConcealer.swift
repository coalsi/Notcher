//
//  CursorConcealer.swift
//  Notcher
//
//  Tracks the pointer against Notcher's overlays, and reacts when it is over one:
//
//  * over a rounded screen corner, the pointer hides, as if behind the bezel;
//  * over a notch, either the notch turns see-through so whatever it covers can
//    be read, or the pointer hides the way a real notch occludes it, or nothing
//    happens — the user's choice;
//  * over a control inside a notch (a Stop button, say), none of that: the
//    notch stays solid, the pointer stays visible, and the notch is told which
//    control is under it so it can take the click.
//
//  Two implementation notes worth keeping:
//
//  * `NSCursor.hide()` is the obvious API and does not work here. It only
//    applies while the calling app is active, and a menu bar agent almost never
//    is. `CGDisplayHideCursor` works regardless of activation.
//  * The windows keep `ignoresMouseEvents = true`, so they never swallow a click
//    meant for something else; a notch lifts that only while this class says
//    the pointer is over one of its controls. Position comes from
//    `PointerTracker` rather than from the windows receiving events themselves.
//
//  Leaving the pointer invisible would be a serious failure, so every path that
//  could strand it — no regions left, sleep, teardown, termination — restores it,
//  and the tracker's once-a-second backstop re-checks.
//
//  The pointer is followed only while there is something for it to be over.
//

import AppKit
import CoreGraphics

private extension CGRect {
    /// `contains` leaves out the top and right edges, and a pointer pushed to
    /// the top of the screen reports exactly the top edge — where the notch
    /// and the upper corners are.
    func covers(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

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
            return rect.covers(point)

        case .cornerWedge(let frame, let corner):
            guard frame.covers(point) else { return false }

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

/// A control inside a notch, in screen coordinates.
struct NotchScreenControl {
    let id: String
    /// An area keeps the notch solid; anything else is a button inside one.
    let isArea: Bool
    let rect: CGRect
}

/// What a notch does while the pointer is over it.
enum NotchHoverBehavior: String, CaseIterable {
    /// The notch fades almost away, revealing what it covers.
    case seeThrough
    /// The pointer disappears behind the notch, like a hardware one.
    case hidePointer
    case nothing

    var displayName: String {
        switch self {
        case .seeThrough:  return "See through"
        case .hidePointer: return "Hide pointer"
        case .nothing:     return "Do nothing"
        }
    }
}

@MainActor
final class CursorConcealer: ObservableObject {
    static let shared = CursorConcealer()

    private static let cornersKey = "notcher.hidePointerBehindOverlays"
    private static let notchHoverKey = "notcher.notchHoverBehavior"

    private struct Entry {
        var region: ConcealRegion
        /// Set for notches: told when the notch should turn see-through.
        var onSeeThrough: ((Bool) -> Void)?
        var isSeeThrough = false
        /// Notches only: the controls inside, and who to tell which one the
        /// pointer is over.
        var controls: [NotchScreenControl] = []
        var onHover: ((String?) -> Void)?
        var hovered: String?

        /// The control at `point`. A button wins over the area around it.
        func control(at point: CGPoint) -> NotchScreenControl? {
            controls.first { !$0.isArea && $0.rect.covers(point) }
                ?? controls.first { $0.isArea && $0.rect.covers(point) }
        }
    }

    /// Regions keyed by the object that owns them.
    private var entries: [ObjectIdentifier: Entry] = [:] {
        didSet { if entries.isEmpty != oldValue.isEmpty { updateTracking() } }
    }
    /// Between `start` and `stop`.
    private var isRunning = false
    /// Set while following the pointer: running, with at least one region.
    private var tracking: UUID?

    /// Whether the pointer is currently hidden by us. Keeps hide/show balanced —
    /// CGDisplayHideCursor maintains a counter, so unmatched calls would strand
    /// the pointer.
    private var isConcealed = false

    /// Hide the pointer behind the rounded screen corners.
    @Published var hidesBehindCorners: Bool {
        didSet {
            UserDefaults.standard.set(hidesBehindCorners, forKey: Self.cornersKey)
            evaluate()
        }
    }

    @Published var notchHover: NotchHoverBehavior {
        didSet {
            UserDefaults.standard.set(notchHover.rawValue, forKey: Self.notchHoverKey)
            evaluate()
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        hidesBehindCorners = defaults.object(forKey: Self.cornersKey) as? Bool ?? true
        notchHover = defaults.string(forKey: Self.notchHoverKey).flatMap(NotchHoverBehavior.init(rawValue:)) ?? .seeThrough
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        updateTracking()
        Log.shared.log(.info, "Pointer tracking started (corners=\(hidesBehindCorners), notch=\(notchHover.rawValue))")
    }

    func stop() {
        isRunning = false
        updateTracking()
        for key in entries.keys {
            setSeeThrough(false, for: key)
            setHovered(nil, for: key)
        }
    }

    private func updateTracking() {
        let wanted = isRunning && !entries.isEmpty
        if wanted, tracking == nil {
            tracking = PointerTracker.shared.subscribe { [weak self] in self?.evaluate() }
        } else if !wanted, let token = tracking {
            PointerTracker.shared.unsubscribe(token)
            tracking = nil
            reveal()
        }
    }

    // MARK: Regions

    /// A rounded screen corner: the pointer hides while over it.
    func setRegion(_ region: ConcealRegion, for owner: AnyObject) {
        let key = ObjectIdentifier(owner)
        entries[key] = Entry(region: region, onSeeThrough: nil, isSeeThrough: false)
        evaluate()
    }

    /// A notch body and the controls inside it. `onSeeThrough` is called when
    /// the notch should fade or return, `onHover` when the pointer moves onto
    /// or off a control.
    func setNotchRegion(
        _ rect: CGRect,
        controls: [NotchScreenControl] = [],
        for owner: AnyObject,
        onSeeThrough: @escaping (Bool) -> Void,
        onHover: @escaping (String?) -> Void = { _ in }
    ) {
        let key = ObjectIdentifier(owner)
        let previous = entries[key]
        entries[key] = Entry(
            region: .rect(rect),
            onSeeThrough: onSeeThrough,
            isSeeThrough: previous?.isSeeThrough ?? false,
            controls: controls,
            onHover: onHover,
            hovered: previous?.hovered
        )
        evaluate()
    }

    func removeRegion(for owner: AnyObject) {
        guard entries.removeValue(forKey: ObjectIdentifier(owner)) != nil else { return }
        evaluate()
    }

    // MARK: Evaluation

    private func evaluate() {
        guard tracking != nil else { return }

        let point = NSEvent.mouseLocation
        var shouldConceal = false

        for (key, entry) in entries {
            let inside = entry.region.contains(point)

            if entry.onSeeThrough == nil {
                if inside && hidesBehindCorners { shouldConceal = true }
            } else {
                // Over a control the notch behaves like an ordinary window:
                // solid, pointer showing, ready for a click.
                let control = inside ? entry.control(at: point) : nil
                setHovered(control?.id, for: key)

                let passive = inside && control == nil
                setSeeThrough(passive && notchHover == .seeThrough, for: key)
                if passive && notchHover == .hidePointer { shouldConceal = true }
            }
        }

        shouldConceal ? conceal() : reveal()
    }

    private func setSeeThrough(_ value: Bool, for key: ObjectIdentifier) {
        guard let entry = entries[key], entry.isSeeThrough != value else { return }
        entries[key]?.isSeeThrough = value
        entry.onSeeThrough?(value)
    }

    private func setHovered(_ control: String?, for key: ObjectIdentifier) {
        guard let entry = entries[key], entry.hovered != control else { return }
        entries[key]?.hovered = control
        entry.onHover?(control)
    }

    private func conceal() {
        guard !isConcealed else { return }
        guard CGDisplayHideCursor(CGMainDisplayID()) == .success else {
            Log.shared.log(.warn, "CGDisplayHideCursor failed")
            return
        }
        isConcealed = true
    }

    private func reveal() {
        guard isConcealed else { return }
        // Clear the flag first: if the call fails we must not keep believing the
        // pointer is ours to restore.
        isConcealed = false
        _ = CGDisplayShowCursor(CGMainDisplayID())
    }
}
