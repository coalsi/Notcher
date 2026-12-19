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

extension UsageLimit.Kind {
    /// The kind claude.ai names in its usage reply.
    init(apiKind: String) {
        switch apiKind {
        case "session":        self = .session
        case "weekly_all":     self = .weekly
        case "weekly_scoped":  self = .model
        default:               self = .other(apiKind)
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
        resetsAt.map { "resets \($0.formatted(.dateTime.month(.abbreviated).day()))" }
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
