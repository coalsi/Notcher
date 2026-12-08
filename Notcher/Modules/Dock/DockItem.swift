//
//  DockItem.swift
//  Notcher
//
//  One icon in the dock: an app or the Trash.
//

import AppKit

struct DockItem: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case app
        case trash
        /// The empty gap that opens where a dragged-in app would land.
        case placeholder
    }

    /// Stable across launches: the bundle identifier when there is one, so the
    /// same app matches whether it was found in Apple's Dock settings or among
    /// running apps.
    let id: String
    let kind: Kind
    let name: String
    let url: URL
    let bundleID: String?
    /// The bundle path with symlinks resolved, for matching running apps that
    /// report their location differently (Safari lives in a cryptex, for one).
    let resolvedPath: String

    static func app(url: URL, name: String?, bundleID: String?) -> DockItem {
        DockItem(
            id: "app:" + (bundleID ?? url.standardizedFileURL.path),
            kind: .app,
            name: name ?? url.deletingPathExtension().lastPathComponent,
            url: url,
            bundleID: bundleID,
            resolvedPath: url.resolvingSymlinksInPath().standardizedFileURL.path
        )
    }

    static let trashURL: URL =
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")

    static let trash = DockItem(
        id: "trash",
        kind: .trash,
        name: "Trash",
        url: trashURL,
        bundleID: nil,
        resolvedPath: trashURL.path
    )

    static let placeholder = DockItem(
        id: "placeholder",
        kind: .placeholder,
        name: "",
        url: URL(fileURLWithPath: "/"),
        bundleID: nil,
        resolvedPath: ""
    )

    static let finder = DockItem.app(
        url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
        name: "Finder",
        bundleID: "com.apple.finder"
    )

    /// Whether `app` is this item running.
    @MainActor
    func matches(_ app: NSRunningApplication) -> Bool {
        guard kind == .app else { return false }
        if let bundleID, let other = app.bundleIdentifier {
            return bundleID == other
        }
        guard let appURL = app.bundleURL else { return false }
        return appURL.resolvingSymlinksInPath().standardizedFileURL.path == resolvedPath
    }
}

// In an extension so the struct keeps its memberwise initializer.
extension DockItem {
    /// How a pinned app is saved.
    var stored: [String: String] {
        var values = ["path": url.path, "name": name]
        if let bundleID { values["bundleID"] = bundleID }
        return values
    }

    /// A saved pinned app, or nil if it has since been deleted.
    init?(stored values: [String: String]) {
        guard let path = values["path"], FileManager.default.fileExists(atPath: path) else { return nil }
        self = .app(url: URL(fileURLWithPath: path), name: values["name"], bundleID: values["bundleID"])
    }
}
