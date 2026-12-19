//
//  CodexSettings.swift
//  Notcher
//
//  What the Codex widget shows on one display. Every property publishes on
//  change and persists on change; the module observes each settings object and
//  asks the registry to reconcile.
//

import SwiftUI

@MainActor
final class CodexSettings: ObservableObject {
    static let scope = "codex"

    private let defaults: DisplayDefaults

    @Published var pacingDisplayMode: PacingDisplayMode { didSet { defaults.set(pacingDisplayMode.rawValue, "pacingDisplayMode") } }
    @Published var showSession: Bool { didSet { defaults.set(showSession, "showSession") } }
    @Published var showWeekly: Bool { didSet { defaults.set(showWeekly, "showWeekly") } }
    /// Show the fill bar beneath each percentage.
    @Published var showBars: Bool { didSet { defaults.set(showBars, "showBars") } }
    /// Show the clock time each limit resets at, as a last line.
    @Published var showResetTime: Bool { didSet { defaults.set(showResetTime, "showResetTime") } }

    init(display: String) {
        defaults = DisplayDefaults(display: display, scope: Self.scope)

        pacingDisplayMode = defaults.string("pacingDisplayMode").flatMap(PacingDisplayMode.init(rawValue:)) ?? .arrowWithTime
        showSession = defaults.bool("showSession", default: true)
        showWeekly = defaults.bool("showWeekly", default: true)
        showBars = defaults.bool("showBars", default: true)
        showResetTime = defaults.bool("showResetTime", default: true)
    }
}
