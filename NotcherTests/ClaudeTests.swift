//
//  ClaudeTests.swift
//  NotcherTests
//
//  Reading claude.ai's usage reply, the texts made from it, and the spend
//  history kept on disk. Nothing here talks to claude.ai or touches the
//  Keychain.
//

import Foundation
import Testing

private func date(_ iso: String) -> Date {
    try! Date.ISO8601FormatStyle().parse(iso)
}

private func limit(
    _ kind: UsageLimit.Kind = .session, percent: Double = 0, resetsAt: Date? = nil
) -> UsageLimit {
    UsageLimit(id: "test", kind: kind, label: "Test", percent: percent, severity: .normal, resetsAt: resetsAt, isActive: false)
}

@Suite @MainActor struct UsageParsingTests {
    private let now = date("2026-12-08T10:00:00Z")

    @Test func theLimitsArrayIsReadAsSent() throws {
        let reply = Data("""
        {
          "limits": [
            {"kind": "session", "percent": 42, "severity": "warning",
             "resets_at": "2026-12-08T15:00:00.123Z", "is_active": true},
            {"kind": "weekly_all", "percent": 10.5, "severity": "normal", "resets_at": "2026-12-12T09:00:00Z"},
            {"kind": "weekly_scoped", "percent": 77, "severity": "critical",
             "scope": {"model": {"display_name": "Opus"}}},
            {"kind": "weekly_scoped", "percent": 90, "scope": {"model": {"display_name": "Sonnet"}}},
            {"kind": "mystery", "percent": 5},
            {"percent": 5}
          ],
          "spend": {"used": {"amount_minor": 13919, "exponent": 2}, "limit": {"amount_minor": 20000}, "enabled": true},
          "seven_day_breakdown": {"rows": [
            {"key": "claude_code", "display_name": "Claude Code", "percent": 80},
            {"key": "nameless", "percent": 20}
          ]},
          "promo_grant": {"limit_dollars": 100, "used_dollars": 12.5, "resets_at": "2027-01-01T00:00:00Z"}
        }
        """.utf8)

        let usage = try ClaudeUsageManager.parseUsage(reply, now: now)
        #expect(usage.lastUpdated == now)

        // The two entries Notcher has no heading for are left out.
        #expect(usage.limits.count == 4)

        let session = try #require(usage.session)
        #expect(session.percent == 42)
        #expect(session.severity == .warning)
        #expect(session.isActive)
        #expect(session.label == "Session")
        let resets = try #require(session.resetsAt)
        #expect(abs(resets.timeIntervalSince(date("2026-12-08T15:00:00Z")) - 0.123) < 0.001)

        // A time without fractional seconds is read too.
        #expect(usage.weekly?.resetsAt == date("2026-12-12T09:00:00Z"))
        #expect(usage.weekly?.percent == 10.5)

        // Busiest model first; a missing severity is normal.
        #expect(usage.modelLimits.map(\.label) == ["Sonnet", "Opus"])
        #expect(usage.modelLimits.map(\.severity) == [.normal, .critical])
        #expect(Set(usage.limits.map(\.id)).count == 4)

        #expect(usage.bindingLimit?.kind == .session)

        let spend = try #require(usage.spend)
        #expect(spend.usedText == "$139.19")
        #expect(spend.limitText == "$200")
        #expect(spend.capText == "of $200")
        #expect(spend.statusText == nil)

        #expect(usage.productBreakdown == [ProductShare(id: "claude_code", name: "Claude Code", percent: 80)])

        let allowance = try #require(usage.allowances.first)
        #expect(usage.allowances.count == 1)
        #expect(allowance.id == "promo_grant")
        #expect(allowance.percent == 12.5)
        #expect(allowance.usedText == "$12.50")
        #expect(allowance.limitText == "$100")
    }

    @Test func theOlderShapeIsStillRead() throws {
        let reply = Data("""
        {
          "five_hour": {"utilization": 91, "resets_at": "2026-12-08T15:00:00Z"},
          "seven_day": {"utilization": 76},
          "seven_day_opus": {"utilization": 0},
          "seven_day_sonnet": {"utilization": 12},
          "extra_usage": {"used_credits": 13919.0, "monthly_limit": null,
                          "is_enabled": false, "disabled_reason": "out_of_credits"}
        }
        """.utf8)

        let usage = try ClaudeUsageManager.parseUsage(reply, now: now)

        // This shape carries no severity, so it comes from the percentage.
        #expect(usage.session?.severity == .critical)
        #expect(usage.weekly?.severity == .warning)
        #expect(usage.weekly?.resetsAt == nil)
        // A model with nothing used is not shown.
        #expect(usage.modelLimits.map(\.label) == ["Sonnet"])
        // Nothing is flagged active, so the fullest limit is the binding one.
        #expect(usage.bindingLimit?.kind == .session)

        let spend = try #require(usage.spend)
        // Already in cents, despite being a float.
        #expect(spend.usedMinor == 13919)
        #expect(spend.usedText == "$139.19")
        #expect(spend.limitMinor == nil)
        #expect(spend.limitText == "No limit")
        #expect(spend.capText == "this month")
        #expect(spend.statusText == "Credit balance is empty — usage past plan limits is paused")
    }

    @Test func noSpendMeansNoSpendColumn() throws {
        let usage = try ClaudeUsageManager.parseUsage(Data(#"{"limits": []}"#.utf8), now: now)
        #expect(usage.spend == nil)
        #expect(usage.limits.isEmpty)
        #expect(usage.bindingLimit == nil)
    }

    @Test(arguments: [
        "<!DOCTYPE html><html><body>Sign in</body></html>",
        "",
        "{}",
        "[]",
        #"{"error": {"type": "rate_limit_error"}}"#,
    ])
    func aReplyThatIsNotUsageIsAFailure(reply: String) {
        #expect(throws: ClaudeAPIError.unreadable) {
            try ClaudeUsageManager.parseUsage(Data(reply.utf8))
        }
    }
}

@Suite struct UsageLimitTests {
    private let now = date("2026-12-08T10:00:00Z")

    /// English, in UTC, whatever the Mac running the tests uses.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    /// The formatter puts a narrow no-break space before AM and PM.
    private func plain(_ text: String?) -> String? {
        text?.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test func theCountdownUsesTheTwoLargestUnits() {
        func text(_ seconds: TimeInterval) -> String? {
            limit(resetsAt: now.addingTimeInterval(seconds)).timeRemainingText(now: now)
        }
        #expect(text(2 * 86_400 + 4 * 3600 + 120) == "2d 4h left")
        #expect(text(3 * 86_400) == "3d left")
        #expect(text(3 * 3600 + 20 * 60) == "3h 20m left")
        #expect(text(3 * 3600) == "3h left")
        #expect(text(45 * 60 + 30) == "45m left")
        #expect(text(20) == "0m left")
        #expect(text(-60) == nil)
        #expect(limit().timeRemainingText(now: now) == nil)
    }

    @Test func aResetTodayIsAClockTime() {
        let today = limit(resetsAt: date("2026-12-08T15:40:00Z"))
        #expect(plain(today.resetClockText(now: now, calendar: calendar)) == "at 3:40 PM")
    }

    @Test func aResetAnotherDayNamesTheDay() {
        let onTheHour = limit(resetsAt: date("2026-12-10T09:00:00Z"))
        #expect(plain(onTheHour.resetClockText(now: now, calendar: calendar)) == "Thu at 9 AM")

        let offTheHour = limit(resetsAt: date("2026-12-10T09:30:00Z"))
        #expect(plain(offTheHour.resetClockText(now: now, calendar: calendar)) == "Thu at 9:30 AM")
    }

    @Test func aResetASecondShortOfMidnightReadsAsMidnight() {
        let nearly = limit(resetsAt: date("2026-12-08T23:59:59Z"))
        #expect(plain(nearly.resetClockText(now: now, calendar: calendar)) == "Wed at 12 AM")
    }

    @Test func aResetInThePastHasNoText() {
        let past = limit(resetsAt: now.addingTimeInterval(-1))
        #expect(past.resetClockText(now: now, calendar: calendar) == nil)
        #expect(past.pacing(now: now) == nil)
    }

    @Test func pacingComparesUseWithAnEvenSpend() {
        // Halfway through a five-hour session, an even spend is 50%.
        func pacing(_ percent: Double) -> PacingState? {
            limit(.session, percent: percent, resetsAt: now.addingTimeInterval(150 * 60)).pacing(now: now)
        }
        #expect(pacing(20) == .wayBehind)
        #expect(pacing(35) == .behind)
        #expect(pacing(50) == .onTrack)
        #expect(pacing(70) == .ahead)
        #expect(pacing(90) == .wayAhead)
    }

    @Test func nothingUsedEarlyInAWindowIsOnTrack() {
        let fresh = limit(.weekly, percent: 0, resetsAt: now.addingTimeInterval(6.5 * 86_400))
        #expect(fresh.pacing(now: now) == .onTrack)

        // A reset further off than the window is long: nothing to compare yet.
        let notStarted = limit(.session, percent: 0, resetsAt: now.addingTimeInterval(6 * 3600))
        #expect(notStarted.pacing(now: now) == .onTrack)
    }

    @Test func useWithinAPointOfAnEvenSpendIsOnTrack() {
        // An hour into a week an even spend is 0.6%. Usage comes in whole
        // percents, so 1% is as close to even as it can read.
        let anHourIn = now.addingTimeInterval(7 * 86_400 - 3600)
        #expect(limit(.weekly, percent: 1, resetsAt: anHourIn).pacing(now: now) == .onTrack)
        #expect(limit(.weekly, percent: 3, resetsAt: anHourIn).pacing(now: now) == .wayAhead)

        // Three hours in, even is 1.8%: 1% is no slower than it can be told.
        let threeHoursIn = now.addingTimeInterval(7 * 86_400 - 3 * 3600)
        #expect(limit(.weekly, percent: 1, resetsAt: threeHoursIn).pacing(now: now) == .onTrack)
    }

    @Test func aLimitOfUnknownLengthHasNoPacing() {
        let other = limit(.other("weekly_new"), percent: 50, resetsAt: now.addingTimeInterval(3600))
        #expect(other.pacing(now: now) == nil)
    }

    @Test func pacingBoundaries() {
        #expect(PacingState(ratio: 0.49) == .wayBehind)
        #expect(PacingState(ratio: 0.5) == .behind)
        #expect(PacingState(ratio: 0.8) == .onTrack)
        #expect(PacingState(ratio: 1.2) == .onTrack)
        #expect(PacingState(ratio: 1.6) == .ahead)
        #expect(PacingState(ratio: 1.61) == .wayAhead)
    }
}

@Suite struct CreditSpendTests {
    private func spend(
        used: Int = 0, limit: Int? = nil, enabled: Bool = true, reason: String? = nil, userDisabled: Bool = false
    ) -> CreditSpend {
        CreditSpend(usedMinor: used, limitMinor: limit, exponent: 2, isEnabled: enabled,
                    disabledReason: reason, userDisabled: userDisabled)
    }

    @Test func amountsAreDollarsFromCents() {
        #expect(spend(used: 13919).usedText == "$139.19")
        #expect(spend(used: 5000).usedText == "$50")
        #expect(spend(used: 5).usedText == "$0.05")
        #expect(!spend().hasSpend)
        #expect(spend(used: 1).hasSpend)
    }

    @Test func whyCreditsAreOffIsSaidPlainly() {
        #expect(spend().statusText == nil)
        #expect(spend(enabled: false, userDisabled: true).statusText?.hasPrefix("Usage credits are turned off") == true)
        #expect(spend(enabled: false, reason: "payment_failed").statusText == "Credits off (payment failed)")
        #expect(spend(enabled: false).statusText == "Credits are turned off")
    }
}

@Suite @MainActor struct SpendHistoryTests {
    private func spend(_ cents: Int) -> CreditSpend {
        CreditSpend(usedMinor: cents, limitMinor: nil, exponent: 2, isEnabled: true, disabledReason: nil, userDisabled: false)
    }

    /// A history file in a folder of its own, removed afterwards.
    private func withScratchFile(_ body: (URL) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("spend-history.json"))
    }

    @Test func aMonthKeepsTheHighestAmountSeen() {
        withScratchFile { file in
            let history = SpendHistory(fileURL: file)
            history.record(spend(500), at: date("2026-10-03T12:00:00Z"))
            history.record(spend(1200), at: date("2026-10-20T12:00:00Z"))
            // A lower reading later in the month is ignored.
            history.record(spend(900), at: date("2026-10-25T12:00:00Z"))

            #expect(history.months.count == 1)
            #expect(history.months[0].month == "2026-10")
            #expect(history.months[0].usedMinor == 1200)
            #expect(history.months[0].lastUpdated == date("2026-10-20T12:00:00Z"))
            #expect(history.months[0].amountText == "$12.00")
        }
    }

    @Test func monthsAreListedNewestFirstAndSurviveARelaunch() {
        withScratchFile { file in
            let history = SpendHistory(fileURL: file)
            history.record(spend(300), at: date("2026-11-02T00:00:00Z"))
            history.record(spend(100), at: date("2026-09-15T00:00:00Z"))
            history.record(spend(200), at: date("2026-10-15T00:00:00Z"))
            #expect(history.months.map(\.month) == ["2026-11", "2026-10", "2026-09"])

            #expect(SpendHistory(fileURL: file).months == history.months)
        }
    }

    @Test func monthsAreUTCMonthsWhereverTheMacIs() {
        // Late on the 31st in California is already November in UTC.
        #expect(MonthlySpend.key(for: date("2026-10-31T23:30:00-07:00")) == "2026-11")
        #expect(MonthlySpend.key(for: date("2026-10-31T23:59:59Z")) == "2026-10")
        #expect(MonthlySpend.key(for: date("2027-01-01T00:00:00Z")) == "2027-01")

        // Named in UTC too: west of Greenwich, local time would call this December 2025.
        let january = MonthlySpend(month: "2026-01", usedMinor: 0, exponent: 2, lastUpdated: Date())
        #expect(january.title.contains("2026"))
        #expect(MonthlySpend(month: "nonsense", usedMinor: 0, exponent: 2, lastUpdated: Date()).title == "nonsense")
    }

    @Test func aFileThatCannotBeReadIsKeptNotOverwritten() throws {
        try withScratchFile { file in
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let damaged = Data("not json at all".utf8)
            try damaged.write(to: file)

            let history = SpendHistory(fileURL: file)
            #expect(history.months.isEmpty)

            let aside = file.deletingLastPathComponent().appendingPathComponent("spend-history.unreadable.json")
            #expect(try Data(contentsOf: aside) == damaged)

            // Recording starts a new file and leaves the old one alone.
            history.record(spend(100), at: date("2026-12-01T00:00:00Z"))
            #expect(SpendHistory(fileURL: file).months.map(\.month) == ["2026-12"])
            #expect(try Data(contentsOf: aside) == damaged)
        }
    }
}
