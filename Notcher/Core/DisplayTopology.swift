//
//  DisplayTopology.swift
//  Notcher
//
//  An immutable snapshot of the connected displays.
//
//  Modules read topology from this value type rather than touching `NSScreen`
//  directly. `NSScreen` objects are invalidated when the display configuration
//  changes, so holding one across a reconfiguration yields stale coordinates
//  and windows on the wrong screen.
//

import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return deviceDescription[key] as? CGDirectDisplayID ?? 0
    }

    /// A key for this display that survives restarts and reconnects.
    ///
    /// `CGDirectDisplayID` does not: macOS hands the numbers out afresh each
    /// session, so the same monitor can be 1 today and 3 tomorrow. Everything
    /// stored per display is keyed by the display's UUID instead, which is what
    /// macOS itself uses to remember arrangement and resolution. Two monitors
    /// of the same model get different UUIDs.
    var displayKey: String {
        DisplayTopology.key(for: displayID)
    }
}

/// One display at a moment in time.
struct DisplaySnapshot: Equatable, Identifiable, Sendable {
    let id: CGDirectDisplayID
    /// Stable identity, used for everything saved per display.
    let key: String
    let name: String
    /// Full screen bounds in global coordinates. Deliberately not the visible
    /// frame as well: that changes whenever the Dock or menu bar hides, which
    /// is not a change to the displays.
    let frame: CGRect
}

/// The full set of connected displays at a moment in time.
struct DisplayTopology: Equatable, Sendable {
    let displays: [DisplaySnapshot]

    static let empty = DisplayTopology(displays: [])

    /// Capture the current state of the system.
    @MainActor
    static func current() -> DisplayTopology {
        DisplayTopology(displays: NSScreen.screens.map { screen in
            DisplaySnapshot(
                id: screen.displayID,
                key: screen.displayKey,
                name: screen.localizedName,
                frame: screen.frame
            )
        })
    }

    /// The stable key for a display id, falling back to the id itself for the
    /// rare display that reports no UUID.
    static func key(for id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) as String? else {
            return "display-\(id)"
        }
        return string
    }

    func display(key: String) -> DisplaySnapshot? {
        displays.first { $0.key == key }
    }

    /// The display under a point in global screen coordinates.
    func display(containing point: CGPoint) -> DisplaySnapshot? {
        // A click in the top row of pixels can report y equal to the frame's
        // upper edge, which `contains` treats as outside.
        displays.first { $0.frame.contains(point) }
            ?? displays.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    func display(id: CGDirectDisplayID) -> DisplaySnapshot? {
        displays.first { $0.id == id }
    }

    /// The main display. Returns nil when no displays are connected.
    var primary: DisplaySnapshot? {
        display(id: CGMainDisplayID()) ?? displays.first
    }

    var isEmpty: Bool { displays.isEmpty }

    var summary: String {
        guard !displays.isEmpty else { return "no displays" }
        return displays
            .map { "\($0.name.isEmpty ? "Display" : $0.name)#\($0.id) \(Int($0.frame.width))x\(Int($0.frame.height))" }
            .joined(separator: ", ")
    }
}
