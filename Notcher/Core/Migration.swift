//
//  Migration.swift
//  Notcher
//
//  One-time move of settings saved by the version before per-display settings.
//

import Foundation
import CoreGraphics

enum Migration {
    private static let perDisplayKey = "notcher.migratedPerDisplay"

    /// From "each widget is assigned to a display" to "each display has its
    /// own widgets and settings".
    ///
    /// Every widget that was switched on becomes switched on for the display it
    /// was assigned to, carrying its settings with it. The two Claude slots
    /// collapse into the one Claude widget, each slot's settings going to the
    /// display that slot was on. Displays are recorded by their stable key; a
    /// saved display id that no longer exists maps to the main display, which
    /// is where such a widget was already being shown.
    @MainActor
    static func runPerDisplayIfNeeded(topology: DisplayTopology) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: perDisplayKey) else { return }
        // Without a display there is nothing to map onto; try again next launch.
        guard let primary = topology.primary else { return }

        func display(forSavedID key: String) -> String {
            guard let id = defaults.object(forKey: key) as? Int,
                  let found = topology.display(id: CGDirectDisplayID(id)) else { return primary.key }
            return found.key
        }

        func copy(_ pairs: [(old: String, new: String)], from oldPrefix: String, to target: DisplayDefaults) {
            for pair in pairs {
                if let value = defaults.object(forKey: oldPrefix + pair.old) { target.set(value, pair.new) }
            }
        }

        var enabled: [String: Set<String>] = [:]

        for slot in ["claudestats", "claudestats2"] where defaults.bool(forKey: "notcher.module.\(slot).enabled") {
            let key = display(forSavedID: "notcher.\(slot).displayID")
            enabled["claude", default: []].insert(key)
            copy([("showSession", "showSession"), ("showWeekly", "showWeekly"), ("showOpus", "showModelLimit"),
                  ("showBars", "showBars"), ("pacingDisplayMode", "pacingDisplayMode")],
                 from: "notcher.\(slot).", to: DisplayDefaults(display: key, scope: "claude"))
            if let interval = defaults.object(forKey: "notcher.\(slot).refreshInterval") {
                defaults.set(interval, forKey: "notcher.claude.refreshInterval")
            }
        }

        if defaults.bool(forKey: "notcher.module.musicnotch.enabled") {
            let key = display(forSavedID: "notcher.musicnotch.displayID")
            enabled["musicnotch", default: []].insert(key)
            copy([("textAlignment", "textAlignment")],
                 from: "notcher.musicnotch.", to: DisplayDefaults(display: key, scope: "musicnotch"))
        }

        if defaults.bool(forKey: "notcher.module.memory.enabled") {
            let key = display(forSavedID: "notcher.memory.displayID")
            enabled["memory", default: []].insert(key)
            copy([("showJobs", "showJobs"), ("maxJobs", "maxJobs"), ("showSwap", "showSwap"), ("showDisk", "showDisk")],
                 from: "notcher.memory.", to: DisplayDefaults(display: key, scope: "memory"))
        }

        // Corners were on for every display except an explicit list of ids.
        if defaults.bool(forKey: "notcher.module.cornerradius.enabled") {
            let disabled = Set(defaults.array(forKey: "CornerRadiusDisabledDisplays") as? [Int] ?? [])
            for display in topology.displays where !disabled.contains(Int(display.id)) {
                enabled["cornerradius", default: []].insert(display.key)
            }
        }

        for (module, displays) in enabled {
            defaults.set(displays.sorted(), forKey: Module.displaysKey(for: module))
        }

        // Widget order was one list; give every display a copy, with the two
        // Claude slots folded into "claude".
        if let order = defaults.stringArray(forKey: "notcher.notch.order") {
            var seen = Set<String>()
            let mapped = order
                .map { $0.hasPrefix("claudestats") ? "claude" : $0 }
                .filter { seen.insert($0).inserted }
            for display in topology.displays {
                DisplayDefaults(display: display.key).set(mapped, "order")
            }
        }

        // The old shared notch size stays where it is: it is the size a display
        // starts from until it is given one of its own.

        defaults.set(true, forKey: perDisplayKey)
        Log.shared.log(.info, "Migrated to per-display settings — " + enabled
            .map { "\($0.key) on \($0.value.count)" }.sorted().joined(separator: ", "))
    }
}
