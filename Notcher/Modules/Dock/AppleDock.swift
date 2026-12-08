//
//  AppleDock.swift
//  Notcher
//
//  Everything Notcher does with Apple's own Dock: reading the apps pinned in
//  it, and keeping it out of sight while Notcher's dock is in use.
//
//  Apple's Dock cannot simply be quit: the same process runs Mission Control,
//  Spaces, the app switcher (⌘-Tab) and the Apps launcher, and macOS restarts
//  it at once anyway. So it stays running, set to auto-hide with a reveal
//  delay so long (1000 s) that it never appears.
//
//  The user's own values are saved before anything is changed, and saved only
//  once: if Notcher is killed and starts again, the Dock is already in its
//  hidden state, and saving again would record the hidden values as "original".
//
//  A Notcher that crashes puts the Dock back on its way down (`Log.runOnCrash`).
//  One that is killed outright cannot; the Dock then stays hidden until Notcher
//  runs again or `Notcher --restore-dock` is used.
//

import AppKit

@MainActor
enum AppleDock {
    private static let bundleID = "com.apple.dock"
    private static var domain: CFString { bundleID as CFString }
    private static let savedKey = "notcher.dock.savedAppleDockSettings"
    nonisolated private static let hiddenDelay = 1000.0

    // MARK: Hiding

    /// Whether Notcher has hidden the Dock and not yet put it back.
    static var isHidden: Bool {
        UserDefaults.standard.dictionary(forKey: savedKey) != nil
    }

    static func hide() {
        let autohide = read("autohide") as? NSNumber
        let delay = read("autohide-delay") as? NSNumber

        if !isHidden {
            let saved = settingsToSave(autohide: autohide, delay: delay)
            UserDefaults.standard.set(saved, forKey: savedKey)
            Log.shared.log(.info, "Dock: saved Apple's Dock settings \(saved)")
        }
        Log.runOnCrash("--restore-dock")

        guard !isHiddenState(autohide: autohide, delay: delay) else { return }
        write("autohide", NSNumber(value: true))
        write("autohide-delay", NSNumber(value: hiddenDelay))
        restart()
        Log.shared.log(.info, "Dock: Apple's Dock hidden")
    }

    /// Put back the settings saved by `hide()`. With `orphaned`, also puts
    /// back a Dock that is in the hidden state with nothing saved for it.
    static func restore(orphaned: Bool = false) {
        defer { Log.runOnCrash(nil) }
        let saved = UserDefaults.standard.dictionary(forKey: savedKey)
        if saved == nil {
            guard orphaned, isHiddenState(autohide: read("autohide") as? NSNumber,
                                          delay: read("autohide-delay") as? NSNumber) else { return }
        }

        // A setting that was not saved goes back to not being set at all,
        // which for both of these is a Dock that shows.
        write("autohide", saved?["autohide"] as? NSNumber)
        write("autohide-delay", saved?["autohide-delay"] as? NSNumber)
        restart()
        UserDefaults.standard.removeObject(forKey: savedKey)
        Log.shared.log(.info, "Dock: Apple's Dock restored")
    }

    /// The state `hide()` leaves the Dock in. Nobody sets this by hand.
    nonisolated static func isHiddenState(autohide: NSNumber?, delay: NSNumber?) -> Bool {
        autohide?.boolValue == true && delay?.doubleValue == hiddenDelay
    }

    /// What to remember of the Dock's settings before hiding it. A Dock
    /// already in the hidden state was left that way by something that never
    /// put it back: those are nobody's settings, and remembering none restores
    /// a Dock that shows.
    nonisolated static func settingsToSave(autohide: NSNumber?, delay: NSNumber?) -> [String: NSNumber] {
        guard !isHiddenState(autohide: autohide, delay: delay) else { return [:] }
        var saved: [String: NSNumber] = [:]
        if let autohide { saved["autohide"] = autohide }
        if let delay { saved["autohide-delay"] = delay }
        return saved
    }

    private static func read(_ key: String) -> CFPropertyList? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key as CFString, domain)
    }

    /// Nil removes the setting.
    private static func write(_ key: String, _ value: NSNumber?) {
        CFPreferencesSetAppValue(key as CFString, value, domain)
        CFPreferencesAppSynchronize(domain)
    }

    /// The Dock rereads its settings when it starts; macOS relaunches it at once.
    private static func restart() {
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            kill(dock.processIdentifier, SIGTERM)
        }
    }

    // MARK: Reading

    /// The apps pinned in Apple's Dock, in order. Finder is not listed in its
    /// settings — Apple's Dock always puts it first — so it is added here.
    static func pinnedApps() -> [DockItem] {
        var items: [DockItem] = [.finder]
        var seen: Set<String> = [DockItem.finder.id]

        guard let tiles = read("persistent-apps") as? [[String: Any]] else {
            Log.shared.log(.warn, "Dock: no pinned apps in Apple's Dock settings")
            return items
        }

        for tile in tiles {
            // Spacer tiles have no file data and are skipped.
            guard let data = tile["tile-data"] as? [String: Any],
                  let fileData = data["file-data"] as? [String: Any],
                  let urlString = fileData["_CFURLString"] as? String else { continue }

            // Type 15 is a file:// URL string; 0 is a plain POSIX path.
            let url: URL? = (fileData["_CFURLStringType"] as? Int) == 0
                ? URL(fileURLWithPath: urlString)
                : URL(string: urlString)
            guard let url, FileManager.default.fileExists(atPath: url.path) else { continue }

            let bundleID = data["bundle-identifier"] as? String ?? Bundle(url: url)?.bundleIdentifier
            let item = DockItem.app(url: url, name: data["file-label"] as? String, bundleID: bundleID)
            if seen.insert(item.id).inserted { items.append(item) }
        }

        Log.shared.log(.info, "Dock: read \(items.count) pinned apps from Apple's Dock")
        return items
    }

    /// Apple's Dock icon size, in points.
    static func tileSize() -> CGFloat? {
        (read("tilesize") as? NSNumber).map { CGFloat($0.doubleValue) }
    }
}
