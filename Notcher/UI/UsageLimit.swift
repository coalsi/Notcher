//
//  UsageLimit.swift
//  Notcher
//
//  A usage limit of an AI account — so much of a window used, starting again
//  at a set time — and the notch column that draws one. Shared by the Claude
//  and Codex widgets, which is what makes the two read as a pair.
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
        /// A window of some other kind, named as its source names it.
        case other(String)
    }

    /// How close to running out. Claude reports its own; for Codex, Notcher
    /// goes by how full the window is.
    enum Severity: String, Sendable {
        case normal, warning, critical

        var color: Color {
            switch self {
            case .normal:   return .notchTeal
            case .warning:  return .notchAmber
            case .critical: return .notchAlert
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

    // The texts and the pacing below depend on the time, so whatever draws
    // them has to redraw as it passes (see `ClaudeStatsView`, `CodexView`).

    /// Countdown to reset, e.g. "2d 4h left".
    func timeRemainingText(now: Date = Date()) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }

        let minutes = Int(resetsAt.timeIntervalSince(now) / 60)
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

    /// When the limit resets, as a clock time: "at 3:40 PM" today, otherwise
    /// "Thu at 9 AM".
    func resetClockText(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let exact = resetsAt, exact > now else { return nil }
        // To the nearest minute: the API's time wobbles by a second or so, and
        // a reset at midnight should not read as 11:59 PM on some refreshes.
        let resetsAt = Date(timeIntervalSinceReferenceDate: (exact.timeIntervalSinceReferenceDate / 60).rounded() * 60)

        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        if let locale = calendar.locale { style.locale = locale }

        if calendar.isDate(resetsAt, inSameDayAs: now) {
            return "at " + resetsAt.formatted(style.hour().minute())
        }
        // Minutes only when the reset is not on the hour.
        let onTheHour = calendar.component(.minute, from: resetsAt) == 0
        let time = resetsAt.formatted(onTheHour ? style.hour() : style.hour().minute())
        return "\(resetsAt.formatted(style.weekday(.abbreviated))) at \(time)"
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
    func pacing(now: Date = Date()) -> PacingState? {
        guard let windowMinutes, let resetsAt, resetsAt > now else { return nil }

        let minutesRemaining = resetsAt.timeIntervalSince(now) / 60
        let minutesElapsed = windowMinutes - minutesRemaining
        guard minutesElapsed > 0 else { return .onTrack }

        // No usage early in a window is fine, not "way under".
        if percent <= 0 && minutesElapsed < windowMinutes * 0.1 { return .onTrack }

        let idealUsage = (minutesElapsed / windowMinutes) * 100
        guard idealUsage > 0 else {
            // Barely into the window; any usage is technically an infinite rate.
            return percent > 10 ? .wayAhead : (percent > 0 ? .ahead : .onTrack)
        }

        // Usage comes in whole percents. Within a point of even is as close as
        // it can read, which matters at the start of a week: an hour in, 1%
        // would otherwise count as far too fast.
        if abs(percent - idealUsage) < 1 { return .onTrack }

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
        case .behind:    return .notchTeal
        case .onTrack:   return .notchTeal
        case .ahead:     return .notchAmber
        case .wayAhead:  return .notchAlert
        }
    }
}

/// How much of a limit's pacing its column shows.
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

/// One usage limit, drawn with the shared stat column.
struct LimitColumn: View {
    let limit: UsageLimit
    let size: NotchSize
    let showBar: Bool
    let showResetTime: Bool
    let pacingMode: PacingDisplayMode

    var body: some View {
        let pacing = pacingMode != .hidden ? limit.pacing() : nil

        NotchStatColumn(
            label: limit.label,
            value: "\(Int(limit.percent.rounded()))%",
            valueColor: limit.severity.color,
            accessory: pacing?.arrow,
            accessoryColor: pacing?.color ?? .clear,
            barFraction: showBar ? limit.percent / 100 : nil,
            barColor: limit.severity.color,
            hasBarRow: showBar,
            detail: pacingMode == .arrowWithTime ? limit.timeRemainingText() : nil,
            footnote: showResetTime ? limit.resetClockText() : nil,
            hasFooterRow: showResetTime,
            size: size
        )
    }
}
