//
//  DockSettings.swift
//  Notcher
//
//  Everything the dock remembers. There is one dock, so unlike the notch
//  widgets these are not kept per display — which displays the dock may sit on
//  is the module's own per-display switch.
//

import SwiftUI

@MainActor
final class DockSettings: ObservableObject {
    private enum Key {
        static let style = "notcher.dock.style"
        static let autoHide = "notcher.dock.autoHide"
        static let showsInfo = "notcher.dock.infoBlock"
        static let infoColumns = "notcher.dock.infoColumns"
        static let pinnedApps = "notcher.dock.pinnedApps"
        static let display = "notcher.dock.display"
    }

    private let defaults: UserDefaults

    /// Full or Slim.
    @Published var style: DockStyle {
        didSet { if oldValue != style { defaults.set(style.rawValue, forKey: Key.style) } }
    }

    /// Slide out of sight when the pointer leaves.
    @Published var autoHide: Bool {
        didSet { if oldValue != autoHide { defaults.set(autoHide, forKey: Key.autoHide) } }
    }

    /// The info block after the Trash.
    @Published var showsInfo: Bool {
        didSet { if oldValue != showsInfo { defaults.set(showsInfo, forKey: Key.showsInfo) } }
    }

    /// Which of the info block's columns are switched on.
    @Published var infoColumns: Set<InfoColumn> {
        didSet {
            if oldValue != infoColumns {
                defaults.set(infoColumns.map(\.rawValue).sorted(), forKey: Key.infoColumns)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = defaults.string(forKey: Key.style).flatMap(DockStyle.init(rawValue:)) ?? .slim
        autoHide = defaults.object(forKey: Key.autoHide) as? Bool ?? true
        showsInfo = defaults.object(forKey: Key.showsInfo) as? Bool ?? true
        infoColumns = defaults.stringArray(forKey: Key.infoColumns)
            .map { Set($0.compactMap(InfoColumn.init(rawValue:))) } ?? Set(InfoColumn.allCases)
    }

    func setColumn(_ column: InfoColumn, shown: Bool) {
        if shown {
            infoColumns.insert(column)
        } else {
            infoColumns.remove(column)
        }
    }

    // Not published: nothing draws from these directly.

    /// The pinned apps as saved, in order and without Finder. Nil until the
    /// dock has run once, when it copies them from Apple's Dock.
    var pinnedApps: [[String: String]]? {
        get { defaults.array(forKey: Key.pinnedApps) as? [[String: String]] }
        set { defaults.set(newValue, forKey: Key.pinnedApps) }
    }

    /// Key of the display the dock was last moved to.
    var display: String? {
        get { defaults.string(forKey: Key.display) }
        set { defaults.set(newValue, forKey: Key.display) }
    }
}

extension UserDefaults {
    /// The name of a new domain for stand-in settings, used by tests and
    /// exported pictures so the real ones are left alone. A domain named by a
    /// path is kept in that file, here in the temporary folder: one in
    /// ~/Library/Preferences cannot be removed for good, because the
    /// preferences daemon writes an empty file back some time later.
    static func scratchDomain() -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("NotcherScratch")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(UUID().uuidString).path
    }

    /// Delete a domain made by `scratchDomain()`, and its file.
    static func discardDomain(_ name: String) {
        standard.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(atPath: name + ".plist")
    }
}
