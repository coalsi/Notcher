//
//  DisplayConfig.swift
//  Notcher
//
//  What each display keeps for itself.
//
//  Notcher is configured per display: every monitor has its own notch size, its
//  own set of widgets and its own widget settings, and the menu opened on a
//  monitor controls that monitor. `DisplayConfig` holds the notch-level part of
//  that; `DisplayDefaults` is where everything stored per display is read and
//  written.
//

import SwiftUI

/// Reads and writes the settings saved for one display, optionally scoped to
/// one widget on it: `notcher.display.<display key>.<scope>.<name>`.
struct DisplayDefaults {
    let prefix: String

    init(display: String, scope: String? = nil) {
        prefix = "notcher.display.\(display)." + (scope.map { "\($0)." } ?? "")
    }

    private var store: UserDefaults { .standard }

    func bool(_ name: String, default fallback: Bool) -> Bool {
        store.object(forKey: prefix + name) as? Bool ?? fallback
    }

    func string(_ name: String) -> String? { store.string(forKey: prefix + name) }
    func integer(_ name: String) -> Int? { store.object(forKey: prefix + name) as? Int }
    func strings(_ name: String) -> [String]? { store.stringArray(forKey: prefix + name) }

    func set(_ value: Any?, _ name: String) { store.set(value, forKey: prefix + name) }
}

/// The notch-level settings of one display: its size and the order of its widgets.
@MainActor
final class DisplayConfig: ObservableObject {
    /// Radius of every notch curve — the bottom corners and the curves where it
    /// meets the top of the screen — and of the dock's.
    nonisolated static let cornerRadius: CGFloat = 30

    /// The size a display starts with before it has one of its own.
    static let defaultSizeKey = "notcher.notch.size"

    private static var cache: [String: DisplayConfig] = [:]

    /// The configuration for a display. One shared instance per display, so
    /// every view watching it sees the same changes.
    static func forDisplay(_ key: String) -> DisplayConfig {
        if let existing = cache[key] { return existing }
        let config = DisplayConfig(key: key)
        cache[key] = config
        return config
    }

    private let defaults: DisplayDefaults

    @Published var size: NotchSize {
        didSet {
            guard oldValue != size else { return }
            defaults.set(size.rawValue, "size")
            ModuleRegistry.shared.requestReconcile(reason: "notch size changed")
        }
    }

    /// Whether widgets carry their sideways title ("Claude", "Local").
    @Published var showTitles: Bool {
        didSet {
            guard oldValue != showTitles else { return }
            defaults.set(showTitles, "showTitles")
            ModuleRegistry.shared.requestReconcile(reason: "widget titles changed")
        }
    }

    /// Module ids in left-to-right order. Ids missing from the list keep their
    /// registration order, after the listed ones.
    @Published private(set) var order: [String]

    private init(key: String) {
        defaults = DisplayDefaults(display: key)

        let inherited = UserDefaults.standard.string(forKey: Self.defaultSizeKey).flatMap(NotchSize.init(rawValue:))
        size = defaults.string("size").flatMap(NotchSize.init(rawValue:)) ?? inherited ?? .medium
        showTitles = defaults.bool("showTitles", default: true)
        order = defaults.strings("order") ?? []
    }

    /// Sort widgets left to right.
    func sorted(_ modules: [NotchModule]) -> [NotchModule] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return modules.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? (order.count + a.offset)
            let rb = rank[b.element.id] ?? (order.count + b.offset)
            return ra < rb
        }.map(\.element)
    }

    /// Move a widget one place left (-1) or right (+1) among `neighbours`, the
    /// widgets sharing this display's notch. `all` is every notch widget, so the
    /// stored order stays complete.
    func move(_ module: NotchModule, by offset: Int, among neighbours: [NotchModule], all: [NotchModule]) {
        guard let index = neighbours.firstIndex(where: { $0.id == module.id }) else { return }
        let target = index + offset
        guard neighbours.indices.contains(target) else { return }

        var ids = sorted(all).map(\.id)
        guard let a = ids.firstIndex(of: module.id),
              let b = ids.firstIndex(of: neighbours[target].id) else { return }
        ids.swapAt(a, b)

        order = ids
        defaults.set(ids, "order")
        ModuleRegistry.shared.requestReconcile(reason: "notch order changed")
    }
}
