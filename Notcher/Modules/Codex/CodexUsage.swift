//
//  CodexUsage.swift
//  Notcher
//
//  What Codex says about the account's usage limits, and the limits the widget
//  shows from it.
//
//  Codex, ChatGPT's coding agent, writes the state of the account's limits into
//  its session file after every reply: how much of each window is used and
//  when the window starts again. Notcher reads those records and nothing else.
//  There is no sign-in and no request to OpenAI, so a reading is as fresh as
//  Codex's last reply on this Mac.
//

import Foundation

/// One usage window of the account, as Codex recorded it.
struct CodexWindow: Equatable, Sendable {
    /// 0...100.
    let usedPercent: Double
    /// The window's length: 300 for five hours, 10 080 for a week.
    let windowMinutes: Int
    let resetsAt: Date?
}

/// Paid credit on the account, drawn on once the plan's limits are reached.
struct CodexCredits: Equatable, Sendable {
    let hasCredits: Bool
    let unlimited: Bool
    /// As Codex writes it, e.g. "12.50".
    let balance: String?
}

/// The account's limits as of one reply from Codex.
struct CodexReading: Equatable, Sendable {
    /// When Codex wrote the record.
    let takenAt: Date
    /// Which limit the record is about: "codex" or nothing for the account's
    /// own, another name for a limit one model has to itself.
    let limitID: String?
    let primary: CodexWindow?
    let secondary: CodexWindow?
    /// The ChatGPT plan, e.g. "pro".
    let plan: String?
    let credits: CodexCredits?

    var isAccountLimit: Bool { limitID == nil || limitID == "codex" }

    /// The limits to show, shortest window first. Codex does not always list
    /// them in the same order.
    func limits(now: Date = Date()) -> [UsageLimit] {
        [primary, secondary]
            .compactMap { $0 }
            .sorted { $0.windowMinutes < $1.windowMinutes }
            .map { $0.limit(now: now) }
    }

    /// The limit closest to running out.
    func fullestLimit(now: Date = Date()) -> UsageLimit? {
        limits(now: now).max { $0.percent < $1.percent }
    }
}

extension CodexWindow {
    /// This window as a limit the notch can draw.
    func limit(now: Date) -> UsageLimit {
        // A window past its reset has started again. Any use on this Mac since
        // then would have left a newer record, so it counts from nothing; when
        // the new window ends is not known until Codex says.
        let startedAgain = resetsAt.map { $0 <= now } ?? false
        let percent = startedAgain ? 0 : usedPercent

        return UsageLimit(
            id: "codex-\(windowMinutes)",
            kind: kind,
            label: label,
            percent: percent,
            // Amber from three quarters used, red from nine tenths.
            severity: percent >= 90 ? .critical : percent >= 75 ? .warning : .normal,
            resetsAt: startedAgain ? nil : resetsAt,
            isActive: false
        )
    }

    // Codex gives a five-hour window as 299 minutes as often as 300.
    private var kind: UsageLimit.Kind {
        switch windowMinutes {
        case 295...305:       return .session
        case 10_070...10_090: return .weekly
        default:              return .other("\(windowMinutes)m")
        }
    }

    private var label: String {
        switch kind {
        case .session: return "Session"
        case .weekly:  return "Weekly"
        default:
            if windowMinutes < 60 { return "\(windowMinutes)-minute" }
            return windowMinutes < 1440 ? "\(windowMinutes / 60)-hour" : "\(windowMinutes / 1440)-day"
        }
    }
}

/// What there is to show.
enum CodexUsage: Equatable, Sendable {
    /// Codex keeps no sessions on this Mac: it has not run here.
    case missing
    /// There are sessions, but none of the recent ones holds a usage record.
    case empty
    case reading(CodexReading)

    var reading: CodexReading? {
        if case .reading(let reading) = self { return reading }
        return nil
    }
}
