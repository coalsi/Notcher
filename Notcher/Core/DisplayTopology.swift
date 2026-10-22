//
//  DisplayTopology.swift
//  Notcher
//
//  An immutable snapshot of the connected displays.
//
//  Modules read topology from this value type rather than touching `NSScreen`
//  directly. `NSScreen` objects are invalidated when the display configuration
//  changes, so holding one across a reconfiguration yields stale coordinates —
//  a bug that produced windows positioned on the wrong screen in the previous
//  version of this app.
//

import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return deviceDescription[key] as? CGDirectDisplayID ?? 0
    }
}

/// One display at a moment in time.
struct DisplaySnapshot: Equatable, Identifiable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    /// Full screen bounds in global coordinates.
    let frame: CGRect
    /// Bounds excluding the menu bar and Dock.
    let visibleFrame: CGRect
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
                name: screen.localizedName,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame
            )
        })
    }

    func contains(_ id: CGDirectDisplayID) -> Bool {
        displays.contains { $0.id == id }
    }

    func display(id: CGDirectDisplayID) -> DisplaySnapshot? {
        displays.first { $0.id == id }
    }

    /// The display a module should fall back to when its assigned one is absent.
    /// Returns nil when no displays are connected.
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
