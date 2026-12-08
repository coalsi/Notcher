//
//  ClaudeStatsSettings.swift
//  Notcher
//
//  Settings for the Claude widget.
//
//  What the widget shows is chosen per display, so two monitors can show
//  different limits. How often usage is fetched is one shared setting, because
//  there is one account and one connection behind every display.
//
//  Every property publishes on change and persists on change. The module
//  observes each settings object and asks the registry to reconcile, so a
//  settings edit reaches the window through the same path as a display change.
//

import SwiftUI
import Combine

enum PacingDisplayMode: String, CaseIterable {
    case hidden, arrowOnly, arrowWithTime

    var displayName: String {
        switch self {
        case .hidden:        return "% Only"
        case .arrowOnly:     return "% + Arrow"
        case .arrowWithTime: return "% + Time + Arrow"
        }
    }
}

enum RefreshInterval: Int, CaseIterable {
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300
    case tenMinutes = 600
    case fifteenMinutes = 900
    case thirtyMinutes = 1800

    var displayName: String {
        switch self {
        case .oneMinute:      return "1 minute"
        case .twoMinutes:     return "2 minutes"
        case .fiveMinutes:    return "5 minutes"
        case .tenMinutes:     return "10 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .thirtyMinutes:  return "30 minutes"
        }
    }

    var seconds: TimeInterval { TimeInterval(rawValue) }
}

/// What the Claude widget shows on one display.
@MainActor
final class ClaudeStatsSettings: ObservableObject {
    static let scope = "claude"

    private let defaults: DisplayDefaults

    @Published var pacingDisplayMode: PacingDisplayMode { didSet { defaults.set(pacingDisplayMode.rawValue, "pacingDisplayMode") } }
    @Published var showSession: Bool { didSet { defaults.set(showSession, "showSession") } }
    @Published var showWeekly: Bool { didSet { defaults.set(showWeekly, "showWeekly") } }
    /// Show the API's per-model cap, whatever model it currently reports.
    @Published var showModelLimit: Bool { didSet { defaults.set(showModelLimit, "showModelLimit") } }
    /// Show the fill bar beneath each percentage.
    @Published var showBars: Bool { didSet { defaults.set(showBars, "showBars") } }
    /// Show the clock time each limit resets at, as a last line.
    @Published var showResetTime: Bool { didSet { defaults.set(showResetTime, "showResetTime") } }

    init(display: String) {
        defaults = DisplayDefaults(display: display, scope: Self.scope)

        pacingDisplayMode = defaults.string("pacingDisplayMode").flatMap(PacingDisplayMode.init(rawValue:)) ?? .arrowWithTime
        showSession = defaults.bool("showSession", default: true)
        showWeekly = defaults.bool("showWeekly", default: true)
        showModelLimit = defaults.bool("showModelLimit", default: true)
        showBars = defaults.bool("showBars", default: true)
        showResetTime = defaults.bool("showResetTime", default: true)
    }
}

/// Claude settings that are the same on every display.
@MainActor
final class ClaudeSharedSettings: ObservableObject {
    static let shared = ClaudeSharedSettings()
    static let refreshKey = "notcher.claude.refreshInterval"

    /// How often usage is fetched.
    @Published var refreshInterval: RefreshInterval {
        didSet { UserDefaults.standard.set(refreshInterval.rawValue, forKey: Self.refreshKey) }
    }

    private init() {
        refreshInterval = RefreshInterval(rawValue: UserDefaults.standard.integer(forKey: Self.refreshKey)) ?? .fiveMinutes
    }
}
