//
//  ClaudeStatsSettings.swift
//  Notcher
//
//  Per-slot settings for the ClaudeStats module.
//
//  Every property publishes on change and persists on change. The module
//  observes the object as a whole and asks the registry to reconcile, so a
//  settings edit reaches the window through exactly the same path as a display
//  change. There is no second, settings-only update route to fall out of sync.
//

import SwiftUI
import Combine

/// Which of the two independent Claude notches this is.
enum ClaudeStatsSlot: String, CaseIterable {
    case primary
    case secondary

    var keyPrefix: String {
        switch self {
        case .primary:   return "notcher.claudestats."
        case .secondary: return "notcher.claudestats2."
        }
    }

    var moduleID: String {
        switch self {
        case .primary:   return "claudestats"
        case .secondary: return "claudestats2"
        }
    }

    var displayName: String {
        switch self {
        case .primary:   return "Claude Stats"
        case .secondary: return "Claude Stats 2"
        }
    }
}

enum ClaudeStatsSizePreset: String, CaseIterable {
    case small, medium, large, extraLarge

    var displayName: String {
        switch self {
        case .small:      return "Small"
        case .medium:     return "Medium"
        case .large:      return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    /// Floor on the body width, only reached when very little is on show.
    ///
    /// Deliberately well below what a normal set of stats needs, so
    /// `ClaudeStatsLayout.requiredWidth` decides the width in practice and the
    /// edge insets stay exactly equal on both sides. A larger floor left slack
    /// inside the notch, which pushed the logo away from the leading edge.
    var minimumWidth: CGFloat {
        switch self {
        case .small: return 150
        case .medium: return 170
        case .large: return 190
        case .extraLarge: return 210
        }
    }

    var notchHeight: CGFloat {
        switch self {
        case .small: return 44
        case .medium: return 52
        case .large: return 60
        case .extraLarge: return 68
        }
    }

    /// Taller variant that fits the usage bar beneath each percentage.
    var notchHeightWithBars: CGFloat {
        switch self {
        case .small: return 50
        case .medium: return 58
        case .large: return 68
        case .extraLarge: return 76
        }
    }

    var artworkSize: CGFloat {
        switch self {
        case .small: return 26
        case .medium: return 32
        case .large: return 40
        case .extraLarge: return 48
        }
    }

    var earSize: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 12
        case .large: return 14
        case .extraLarge: return 16
        }
    }

    var titleFontSize: CGFloat {
        switch self {
        case .small: return 9
        case .medium: return 10
        case .large: return 12
        case .extraLarge: return 14
        }
    }

    /// Width of one stat column, and of the bar inside it.
    var columnWidth: CGFloat {
        switch self {
        case .small: return 54
        case .medium: return 64
        case .large: return 76
        case .extraLarge: return 88
        }
    }

    // Credits are supporting information, so every part of that column is a
    // step smaller than the equivalent in a stat column.

    /// "CREDITS" heading. Stat columns use `titleFontSize - 1`.
    var creditsLabelSize: CGFloat { max(titleFontSize - 2, 6) }
    /// The amount. Stat columns use `titleFontSize + 5`.
    var creditsValueSize: CGFloat { titleFontSize + 1 }
    /// The "of $80" line. Stat columns use `titleFontSize - 2`.
    var creditsDetailSize: CGFloat { max(titleFontSize - 3, 5) }

    /// Breathing room at each end of the notch content, so the first and last
    /// items are not flush against the curved edge.
    var edgeInset: CGFloat {
        switch self {
        case .small: return 12
        case .medium: return 14
        case .large: return 16
        case .extraLarge: return 18
        }
    }

    var barHeight: CGFloat {
        switch self {
        case .small: return 3
        case .medium: return 3.5
        case .large: return 4
        case .extraLarge: return 4.5
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .small: return 2
        case .medium: return 4
        case .large: return 5
        case .extraLarge: return 6
        }
    }

    var bottomPadding: CGFloat {
        switch self {
        case .small: return 6
        case .medium: return 8
        case .large: return 10
        case .extraLarge: return 12
        }
    }

    var statSpacing: CGFloat {
        switch self {
        case .small: return 6
        case .medium: return 8
        case .large: return 10
        case .extraLarge: return 12
        }
    }
}

enum NotchTextAlignment: String, CaseIterable {
    case leading, center, trailing

    var displayName: String {
        switch self {
        case .leading:  return "Left"
        case .center:   return "Center"
        case .trailing: return "Right"
        }
    }

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        }
    }

    var alignment: Alignment {
        switch self {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        }
    }
}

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

@MainActor
final class ClaudeStatsSettings: ObservableObject {
    let slot: ClaudeStatsSlot

    @Published var sizePreset: ClaudeStatsSizePreset { didSet { persist() } }
    @Published var textAlignment: NotchTextAlignment { didSet { persist() } }
    @Published var refreshInterval: RefreshInterval { didSet { persist() } }
    @Published var pacingDisplayMode: PacingDisplayMode { didSet { persist() } }
    @Published var showSession: Bool { didSet { persist() } }
    @Published var showWeekly: Bool { didSet { persist() } }
    /// Show the API's per-model cap, whatever model it currently reports.
    @Published var showModelLimit: Bool { didSet { persist() } }
    /// Show the fill bar beneath each percentage.
    @Published var showBars: Bool { didSet { persist() } }

    init(slot: ClaudeStatsSlot) {
        self.slot = slot
        let defaults = UserDefaults.standard
        let p = slot.keyPrefix

        let size = defaults.string(forKey: p + "sizePreset") ?? ""
        sizePreset = ClaudeStatsSizePreset(rawValue: size) ?? .medium

        let align = defaults.string(forKey: p + "textAlignment") ?? ""
        textAlignment = NotchTextAlignment(rawValue: align) ?? .leading

        refreshInterval = RefreshInterval(rawValue: defaults.integer(forKey: p + "refreshInterval")) ?? .fiveMinutes

        let pacing = defaults.string(forKey: p + "pacingDisplayMode") ?? ""
        pacingDisplayMode = PacingDisplayMode(rawValue: pacing) ?? .arrowWithTime

        // object(forKey:) distinguishes "never set" from "set to false".
        showSession = defaults.object(forKey: p + "showSession") as? Bool ?? true
        showWeekly = defaults.object(forKey: p + "showWeekly") as? Bool ?? true
        // "showOpus" is the old key for the per-model cap; reuse it so the
        // preference carries over rather than silently resetting.
        showModelLimit = defaults.object(forKey: p + "showOpus") as? Bool ?? true
        showBars = defaults.object(forKey: p + "showBars") as? Bool ?? true
    }

    private func persist() {
        let defaults = UserDefaults.standard
        let p = slot.keyPrefix
        defaults.set(sizePreset.rawValue, forKey: p + "sizePreset")
        defaults.set(textAlignment.rawValue, forKey: p + "textAlignment")
        defaults.set(refreshInterval.rawValue, forKey: p + "refreshInterval")
        defaults.set(pacingDisplayMode.rawValue, forKey: p + "pacingDisplayMode")
        defaults.set(showSession, forKey: p + "showSession")
        defaults.set(showWeekly, forKey: p + "showWeekly")
        defaults.set(showModelLimit, forKey: p + "showOpus")
        defaults.set(showBars, forKey: p + "showBars")
    }
}
