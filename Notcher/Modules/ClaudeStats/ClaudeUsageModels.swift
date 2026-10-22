//
//  ClaudeUsageModels.swift
//  Notcher
//
//  Types describing the claude.ai usage response.
//
//  The API reports each cap as an entry in a `limits` array carrying its own
//  severity and an `is_active` flag. Notcher uses those directly rather than
//  applying its own colour thresholds, so the notch agrees with what the web UI
//  shows. The older top-level `five_hour` / `seven_day` fields are still read as
//  a fallback for accounts the new shape has not reached.
//
//  Note: the endpoint exposes no token counts — only percentages, reset times,
//  and extra-usage credit spend.
//

import SwiftUI

/// One usage cap.
struct UsageLimit: Identifiable, Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// Rolling 5-hour window.
        case session
        /// 7-day window across all models.
        case weekly
        /// 7-day window for one model, e.g. Opus.
        case model
        case other(String)

        init(apiKind: String) {
            switch apiKind {
            case "session":        self = .session
            case "weekly_all":     self = .weekly
            case "weekly_scoped":  self = .model
            default:               self = .other(apiKind)
            }
        }
    }

    /// Severity as reported by the API.
    enum Severity: String, Sendable {
        case normal, warning, critical

        var color: Color {
            switch self {
            case .normal:   return .claudeTeal
            case .warning:  return .claudeAmber
            case .critical: return .claudeAlert
            }
        }
    }

    let id: String
    let kind: Kind
    /// Short heading: "Session", "Weekly", or the model's own display name.
    let label: String
    let percent: Double
    let severity: Severity
    let resetsAt: Date?
    /// True when this is the cap currently constraining the account.
    let isActive: Bool

    /// Countdown to reset, e.g. "2d 4h left".
    var timeRemainingText: String? {
        guard let resetsAt, resetsAt > Date() else { return nil }

        let minutes = Int(resetsAt.timeIntervalSinceNow / 60)
        let hours = minutes / 60
        let days = hours / 24

        if days > 0 {
            let rem = hours % 24
            return rem > 0 ? "\(days)d \(rem)h left" : "\(days)d left"
        }
        if hours > 0 {
            let rem = minutes % 60
            return rem > 0 ? "\(hours)h \(rem)m left" : "\(hours)h left"
        }
        return "\(max(minutes, 0))m left"
    }

    /// Full length of this window, used for pacing.
    private var windowMinutes: Double? {
        switch kind {
        case .session: return 300        // 5 hours
        case .weekly:  return 10_080     // 7 days
        case .model:   return 10_080
        case .other:   return nil
        }
    }

    /// How the current burn rate compares with spending the window evenly.
    var pacing: PacingState? {
        guard let windowMinutes, let resetsAt, resetsAt > Date() else { return nil }

        let minutesRemaining = resetsAt.timeIntervalSinceNow / 60
        let minutesElapsed = windowMinutes - minutesRemaining
        guard minutesElapsed > 0 else { return .onTrack }

        // No usage early in a window is fine, not "way under".
        if percent <= 0 && minutesElapsed < windowMinutes * 0.1 { return .onTrack }

        let idealUsage = (minutesElapsed / windowMinutes) * 100
        guard idealUsage > 0 else {
            // Barely into the window; any usage is technically an infinite rate.
            return percent > 10 ? .wayAhead : (percent > 0 ? .ahead : .onTrack)
        }

        return PacingState(ratio: percent / idealUsage)
    }
}

/// Burn rate relative to an even spend of the window.
enum PacingState: Sendable {
    case wayBehind, behind, onTrack, ahead, wayAhead

    init(ratio: Double) {
        if ratio < 0.5 { self = .wayBehind }
        else if ratio < 0.8 { self = .behind }
        else if ratio <= 1.2 { self = .onTrack }
        else if ratio <= 1.6 { self = .ahead }
        else { self = .wayAhead }
    }

    /// Arrow shown beside the percentage.
    var arrow: String {
        switch self {
        case .wayBehind: return "↓"
        case .behind:    return "↘"
        case .onTrack:   return "→"
        case .ahead:     return "↗"
        case .wayAhead:  return "↑"
        }
    }

    var color: Color {
        switch self {
        case .wayBehind: return .blue
        case .behind:    return .claudeTeal
        case .onTrack:   return .claudeTeal
        case .ahead:     return .claudeAmber
        case .wayAhead:  return .claudeAlert
        }
    }

    /// Plain-language explanation, used in the settings page.
    var explanation: String {
        switch self {
        case .wayBehind: return "Using far slower than the window allows"
        case .behind:    return "Using slower than the window allows"
        case .onTrack:   return "On track to use the window evenly"
        case .ahead:     return "Using faster than the window allows"
        case .wayAhead:  return "Using much faster than the window allows"
        }
    }
}

/// Extra-usage credit spend for the current billing month. Real money.
struct CreditSpend: Sendable, Equatable {
    /// Spent this month, in minor units (cents).
    let usedMinor: Int
    /// Monthly cap in minor units, or nil when the account has no spend limit.
    let limitMinor: Int?
    let exponent: Int
    /// Whether credits are currently being drawn on.
    let isEnabled: Bool
    /// Why credits are off, e.g. "out_of_credits".
    let disabledReason: String?
    /// The user switched usage credits off on claude.ai.
    let userDisabled: Bool

    var hasSpend: Bool { usedMinor > 0 }
    var hasLimit: Bool { limitMinor != nil }

    private func format(_ minor: Int) -> String {
        let value = Double(minor) / pow(10.0, Double(exponent))
        return value == value.rounded() ? "$\(Int(value))" : String(format: "$%.2f", value)
    }

    var usedText: String { format(usedMinor) }
    var limitText: String { limitMinor.map(format) ?? "No limit" }

    /// Short line under the amount in the notch.
    var capText: String { limitMinor.map { "of \(format($0))" } ?? "this month" }

    /// Plain-language status for the settings page.
    var statusText: String? {
        guard !isEnabled else { return nil }
        if userDisabled {
            return "Usage credits are turned off — usage stops at your plan limits"
        }
        switch disabledReason {
        case "out_of_credits": return "Credit balance is empty — usage past plan limits is paused"
        case .some(let reason): return "Credits off (\(reason.replacingOccurrences(of: "_", with: " ")))"
        case nil: return "Credits are turned off"
        }
    }
}

/// A dollar-denominated allowance the API reports alongside the percentage
/// limits — for example a promotional credit grant. The API identifies these
/// only by internal codename, so Notcher shows the figures without claiming to
/// know exactly what each one is.
struct DollarAllowance: Identifiable, Sendable, Equatable {
    let id: String
    let usedDollars: Double
    let limitDollars: Double
    let resetsAt: Date?

    var percent: Double { limitDollars > 0 ? min(usedDollars / limitDollars * 100, 100) : 0 }
    var usedText: String { String(format: "$%.2f", usedDollars) }
    var limitText: String { String(format: "$%.0f", limitDollars) }

    var resetText: String? {
        guard let resetsAt else { return nil }
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return "resets \(f.string(from: resetsAt))"
    }
}

/// One product's share of this week's usage.
struct ProductShare: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let percent: Double
}

/// A snapshot of the account's usage.
struct ClaudeUsageData: Sendable, Equatable {
    var limits: [UsageLimit] = []
    var spend: CreditSpend?
    /// This week's usage split by product (Claude Code, Chats, …).
    var productBreakdown: [ProductShare] = []
    /// Dollar allowances such as promotional credit grants.
    var allowances: [DollarAllowance] = []
    var planDisplayName: String?
    var lastUpdated: Date?

    var session: UsageLimit? { limits.first { $0.kind == .session } }
    var weekly: UsageLimit? { limits.first { $0.kind == .weekly } }

    /// Per-model caps, busiest first, so the most relevant one leads.
    var modelLimits: [UsageLimit] {
        limits.filter { $0.kind == .model }.sorted { $0.percent > $1.percent }
    }

    /// The cap actually constraining the account right now, if any.
    var bindingLimit: UsageLimit? {
        limits.first { $0.isActive } ?? limits.max { $0.percent < $1.percent }
    }
}
