//
//  CodexTests.swift
//  NotcherTests
//
//  Reading the usage records Codex leaves in its session files, and the limits
//  the widget makes from them. Everything here works on files written to the
//  temporary folder; nothing reads the real ~/.codex.
//

import Foundation
import Testing

private func date(_ iso: String) -> Date {
    try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso)
}

/// One usage record, as Codex writes it after a reply.
private func record(
    at time: String = "2026-12-19T15:10:03.853Z",
    limit: String? = "codex",
    primary: String? = #"{"used_percent":97.0,"window_minutes":10080,"resets_at":1797881288}"#,
    secondary: String? = nil,
    plan: String = "pro"
) -> String {
    let id = limit.map { "\"\($0)\"" } ?? "null"
    return #"{"timestamp":"\#(time)","ordinal":7,"type":"event_msg","payload":{"type":"token_count","#
        + #""info":{"total_token_usage":{"input_tokens":1,"total_tokens":2},"model_context_window":258400},"#
        + #""rate_limits":{"limit_id":\#(id),"limit_name":null,"primary":\#(primary ?? "null"),"#
        + #""secondary":\#(secondary ?? "null"),"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"#
        + #""individual_limit":null,"plan_type":"\#(plan)","rate_limit_reached_type":null}}}"#
}

private func window(_ percent: Double, minutes: Int = 10080, resets: Int = 1_797_881_288) -> String {
    #"{"used_percent":\#(percent),"window_minutes":\#(minutes),"resets_at":\#(resets)}"#
}

/// A line of a session that is not a usage record.
private let reply = #"{"timestamp":"2026-12-19T15:10:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Done."}]}}"#

/// A folder in the temporary folder, removed when the test ends.
private final class Scratch {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notcher-codex-\(UUID().uuidString)")

    init() { try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Write `lines` to a file, each ended by a line break.
    @discardableResult
    func file(_ path: String, _ lines: [String], modified: Date? = nil) -> URL {
        let url = folder.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
        if let modified { setModified(url, modified) }
        return url
    }

    func setModified(_ url: URL, _ date: Date) {
        try! FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}

// MARK: - One line

@Suite struct CodexRecordTests {
    @Test func aUsageRecordIsReadAsWritten() throws {
        let reading = try #require(CodexSessionFile.reading(fromLine: Data(record().utf8)))

        #expect(reading.takenAt == date("2026-12-19T15:10:03.853Z"))
        #expect(reading.primary == CodexWindow(usedPercent: 97, windowMinutes: 10080, resetsAt: Date(timeIntervalSince1970: 1_797_881_288)))
        #expect(reading.secondary == nil)
        #expect(reading.plan == "pro")
        #expect(reading.credits == CodexCredits(hasCredits: false, unlimited: false, balance: "0"))
        #expect(reading.isAccountLimit)
    }

    @Test func bothWindowsAreRead() throws {
        let line = record(primary: window(12.5, minutes: 299, resets: 1_797_700_000), secondary: window(40))
        let reading = try #require(CodexSessionFile.reading(fromLine: Data(line.utf8)))

        #expect(reading.primary?.usedPercent == 12.5)
        #expect(reading.primary?.windowMinutes == 299)
        #expect(reading.secondary?.usedPercent == 40)
        #expect(reading.secondary?.windowMinutes == 10080)
    }

    @Test func aRecordWithNoLimitNameIsTheAccountLimit() throws {
        let reading = try #require(CodexSessionFile.reading(fromLine: Data(record(limit: nil).utf8)))
        #expect(reading.isAccountLimit)
    }

    @Test func aLimitOfItsOwnForOneModelIsNotTheAccountLimit() throws {
        let reading = try #require(CodexSessionFile.reading(fromLine: Data(record(limit: "codex_other").utf8)))
        #expect(!reading.isAccountLimit)
    }

    @Test(arguments: [
        reply,
        #"{"timestamp":"2026-12-19T15:10:03.853Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}"#,
        // The right words in the wrong kind of line.
        #"{"timestamp":"2026-12-19T15:10:03.853Z","type":"response_item","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":5,"window_minutes":10080}}}}"#,
        // A record with no window in it says nothing.
        record(primary: nil),
        #"{"timestamp":"2026-12-19T15:10:03"#,
        "",
    ])
    func anythingElseIsNotAReading(_ line: String) {
        #expect(CodexSessionFile.reading(fromLine: Data(line.utf8)) == nil)
    }
}

// MARK: - One file

@Suite struct CodexSessionFileTests {
    private let scratch = Scratch()

    @Test func theLastRecordInAFileIsTheOneRead() {
        let file = scratch.file("a.jsonl", [
            record(at: "2026-12-19T10:00:00.000Z", primary: window(10)), reply,
            record(at: "2026-12-19T11:00:00.000Z", primary: window(20)), reply,
            record(at: "2026-12-19T12:00:00.000Z", primary: window(30)), reply,
        ])
        #expect(CodexSessionFile.lastReading(in: file)?.primary?.usedPercent == 30)
    }

    @Test func aRecordBehindALongLineIsStillFound() {
        // Far more after the record than the first look at the file's end takes in.
        let long = #"{"type":"response_item","payload":{"text":"\#(String(repeating: "x", count: 20_000))"}}"#
        let file = scratch.file("a.jsonl", [record(primary: window(42)), long, long])
        #expect(CodexSessionFile.lastReading(in: file, firstLook: 1024)?.primary?.usedPercent == 42)
    }

    @Test func aRecordFurtherBackThanTheLimitIsNotLookedFor() {
        let long = #"{"type":"response_item","payload":{"text":"\#(String(repeating: "x", count: 20_000))"}}"#
        let file = scratch.file("a.jsonl", [record(primary: window(42)), long, long])
        #expect(CodexSessionFile.lastReading(in: file, firstLook: 1024, furthestLook: 8192) == nil)
    }

    @Test func aLineStillBeingWrittenIsPassedOver() {
        let whole = record(at: "2026-12-19T10:00:00.000Z", primary: window(10))
        let half = String(record(at: "2026-12-19T11:00:00.000Z", primary: window(20)).dropLast(60))
        let file = scratch.folder.appendingPathComponent("a.jsonl")
        try! Data((whole + "\n" + reply + "\n" + half).utf8).write(to: file)

        #expect(CodexSessionFile.lastReading(in: file)?.primary?.usedPercent == 10)
    }

    @Test func aModelsOwnLimitDoesNotStandInForTheAccounts() {
        let file = scratch.file("a.jsonl", [
            record(limit: "codex", primary: window(55)),
            record(limit: "codex_other", primary: window(3)),
        ])
        #expect(CodexSessionFile.lastReading(in: file)?.primary?.usedPercent == 55)
    }

    @Test func talkAboutUsageRecordsIsNotAUsageRecord() {
        // A reply quoting a record, as it is stored: inside a string, escaped.
        let quoted = record(primary: window(99)).replacingOccurrences(of: "\"", with: "\\\"")
        let talk = #"{"timestamp":"2026-12-19T16:00:00.000Z","type":"response_item","payload":{"type":"message","text":"\#(quoted)"}}"#
        let file = scratch.file("a.jsonl", [record(primary: window(7)), talk])
        #expect(CodexSessionFile.lastReading(in: file)?.primary?.usedPercent == 7)
    }

    @Test func aSessionWithNoRecordsHasNoReading() {
        #expect(CodexSessionFile.lastReading(in: scratch.file("a.jsonl", [reply, reply])) == nil)
        #expect(CodexSessionFile.lastReading(in: scratch.file("empty.jsonl", [])) == nil)
        #expect(CodexSessionFile.lastReading(in: scratch.folder.appendingPathComponent("missing.jsonl")) == nil)
    }
}

// MARK: - All the sessions

@Suite struct CodexSessionScannerTests {
    private let scratch = Scratch()
    private var sessions: URL { scratch.folder.appendingPathComponent("sessions") }

    @Test func theNewestRecordAcrossSessionsWins() async {
        // The session started earlier is the one that was used last.
        scratch.file("sessions/2026/12/17/rollout-a.jsonl", [record(at: "2026-12-19T12:00:00.000Z", primary: window(60))])
        scratch.file("sessions/2026/12/18/rollout-b.jsonl", [record(at: "2026-12-18T09:00:00.000Z", primary: window(20))])
        scratch.file("sessions/2026/12/18/rollout-c.jsonl", [reply])

        let usage = await CodexSessionScanner(folder: sessions).latest()
        #expect(usage.reading?.primary?.usedPercent == 60)
    }

    @Test func aMacWithoutCodexSaysSo() async {
        #expect(await CodexSessionScanner(folder: sessions).latest() == .missing)
    }

    @Test func sessionsWithoutARecordAreNoReading() async {
        scratch.file("sessions/2026/12/18/rollout-a.jsonl", [reply])
        #expect(await CodexSessionScanner(folder: sessions).latest() == .empty)
    }

    @Test func aSessionThatGrowsIsReadAgain() async {
        let scanner = CodexSessionScanner(folder: sessions)
        let first = record(at: "2026-12-19T10:00:00.000Z", primary: window(10))
        scratch.file("sessions/2026/12/19/rollout-a.jsonl", [first])
        #expect(await scanner.latest().reading?.primary?.usedPercent == 10)

        scratch.file("sessions/2026/12/19/rollout-a.jsonl", [first, record(at: "2026-12-19T11:00:00.000Z", primary: window(50))])
        #expect(await scanner.latest().reading?.primary?.usedPercent == 50)
    }

    @Test func aSessionThatHasNotChangedIsNotReadAgain() async {
        let scanner = CodexSessionScanner(folder: sessions)
        let stamp = Date(timeIntervalSince1970: 1_797_000_000)
        let path = "sessions/2026/12/19/rollout-a.jsonl"
        scratch.file(path, [record(primary: window(10.0))], modified: stamp)
        #expect(await scanner.latest().reading?.primary?.usedPercent == 10)

        // Same length, same date: only reading it again would show the difference.
        scratch.file(path, [record(primary: window(20.0))], modified: stamp)
        #expect(await scanner.latest().reading?.primary?.usedPercent == 10)
    }

    @Test func onlyTheLatestDaysAreSearched() async {
        scratch.file("sessions/2026/10/30/rollout-a.jsonl", [record(primary: window(80))])
        scratch.file("sessions/2026/12/18/rollout-b.jsonl", [reply])
        scratch.file("sessions/2026/12/19/rollout-c.jsonl", [reply])

        #expect(await CodexSessionScanner(folder: sessions, days: 2).latest() == .empty)
        #expect(await CodexSessionScanner(folder: sessions, days: 3).latest().reading?.primary?.usedPercent == 80)
    }

    @Test func onlyTheSessionsUsedLastAreRead() async {
        let old = Date(timeIntervalSince1970: 1_797_000_000)
        scratch.file("sessions/2026/12/19/rollout-a.jsonl", [record(primary: window(80))], modified: old)
        scratch.file("sessions/2026/12/19/rollout-b.jsonl", [reply], modified: old.addingTimeInterval(60))
        scratch.file("sessions/2026/12/19/rollout-c.jsonl", [reply], modified: old.addingTimeInterval(120))

        #expect(await CodexSessionScanner(folder: sessions, files: 2).latest() == .empty)
        #expect(await CodexSessionScanner(folder: sessions, files: 3).latest().reading?.primary?.usedPercent == 80)
    }
}

// MARK: - The limits shown

@Suite struct CodexLimitTests {
    private let now = date("2026-12-19T12:00:00.000Z")
    private var later: Date { now.addingTimeInterval(2 * 86_400) }

    private func reading(_ primary: CodexWindow?, _ secondary: CodexWindow? = nil) -> CodexReading {
        CodexReading(takenAt: now, limitID: "codex", primary: primary, secondary: secondary, plan: "pro", credits: nil)
    }

    @Test func aSevenDayWindowIsTheWeeklyLimit() throws {
        let limits = reading(CodexWindow(usedPercent: 41.2, windowMinutes: 10080, resetsAt: later)).limits(now: now)
        let weekly = try #require(limits.first)

        #expect(limits.count == 1)
        #expect(weekly.kind == .weekly)
        #expect(weekly.label == "Weekly")
        #expect(weekly.percent == 41.2)
        #expect(weekly.resetsAt == later)
    }

    @Test func theShortWindowComesFirstWhicheverWayRoundCodexListsThem() {
        let week = CodexWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: later)
        let session = CodexWindow(usedPercent: 12, windowMinutes: 299, resetsAt: now.addingTimeInterval(3600))

        for limits in [reading(week, session).limits(now: now), reading(session, week).limits(now: now)] {
            #expect(limits.map(\.kind) == [.session, .weekly])
            #expect(limits.map(\.label) == ["Session", "Weekly"])
            #expect(Set(limits.map(\.id)).count == 2)
        }
    }

    @Test(arguments: [(720, "12-hour"), (1440, "1-day"), (43_200, "30-day")])
    func aWindowOfAnotherLengthIsNamedByItsLength(minutes: Int, label: String) {
        let limits = reading(CodexWindow(usedPercent: 5, windowMinutes: minutes, resetsAt: later)).limits(now: now)
        #expect(limits.first?.label == label)
        #expect(limits.first?.kind == .other("\(minutes)m"))
    }

    @Test(arguments: [
        (0.0, UsageLimit.Severity.normal), (74.9, .normal), (75.0, .warning), (89.9, .warning), (90.0, .critical), (100.0, .critical),
    ])
    func colourFollowsHowFullTheWindowIs(percent: Double, severity: UsageLimit.Severity) {
        let limits = reading(CodexWindow(usedPercent: percent, windowMinutes: 10080, resetsAt: later)).limits(now: now)
        #expect(limits.first?.severity == severity)
    }

    @Test func aWindowPastItsResetStartsAgainFromNothing() throws {
        let passed = CodexWindow(usedPercent: 97, windowMinutes: 10080, resetsAt: now.addingTimeInterval(-60))
        let limit = try #require(reading(passed).limits(now: now).first)

        // No record since the reset means no use here since the reset; when
        // the new window ends is not known until Codex says.
        #expect(limit.percent == 0)
        #expect(limit.severity == .normal)
        #expect(limit.resetsAt == nil)
    }

    @Test func aWindowWithNoResetTimeIsShownAsItIs() throws {
        let limit = try #require(reading(CodexWindow(usedPercent: 33, windowMinutes: 10080, resetsAt: nil)).limits(now: now).first)
        #expect(limit.percent == 33)
        #expect(limit.resetsAt == nil)
    }

    @Test func theFullestLimitIsTheOneWorthNaming() {
        let week = CodexWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: later)
        let session = CodexWindow(usedPercent: 72, windowMinutes: 300, resetsAt: now.addingTimeInterval(3600))
        #expect(reading(week, session).fullestLimit(now: now)?.label == "Session")
        #expect(reading(nil).fullestLimit(now: now) == nil)
    }
}

// MARK: - Room in the notch

@Suite @MainActor struct CodexLayoutTests {
    private let size = NotchSize.medium
    private let now = date("2026-12-19T12:00:00.000Z")

    private var usage: CodexUsage {
        .reading(CodexReading(
            takenAt: now, limitID: "codex",
            primary: CodexWindow(usedPercent: 12, windowMinutes: 300, resetsAt: now.addingTimeInterval(3600)),
            secondary: CodexWindow(usedPercent: 40, windowMinutes: 10080, resetsAt: now.addingTimeInterval(86_400)),
            plan: "pro", credits: nil
        ))
    }

    private func layout(
        _ usage: CodexUsage, session: Bool = true, weekly: Bool = true, title: Bool = true
    ) -> CodexLayout {
        CodexLayout(
            usage: usage, showSession: session, showWeekly: weekly, showBars: true, showResetTime: true,
            size: size, showTitle: title, now: now
        )
    }

    @Test func eachLimitGetsAColumn() {
        let both = layout(usage)
        #expect(both.limits.map(\.label) == ["Session", "Weekly"])
        #expect(both.contentWidth == size.columnWidth * 2 + size.statSpacing + size.sideTitleAllowance)
        #expect(layout(usage, title: false).contentWidth == size.columnWidth * 2 + size.statSpacing)
    }

    @Test func aLimitSwitchedOffGivesUpItsColumn() {
        #expect(layout(usage, session: false).limits.map(\.label) == ["Weekly"])
        #expect(layout(usage, weekly: false).limits.map(\.label) == ["Session"])
        #expect(layout(usage, session: false).contentWidth == size.columnWidth + size.sideTitleAllowance)
    }

    @Test func nothingToShowLeavesRoomForSayingSo() {
        for empty in [layout(.empty), layout(.missing), layout(usage, session: false, weekly: false)] {
            #expect(empty.isEmpty)
            #expect(empty.contentWidth == CodexLayout.placeholderWidth(size) + size.sideTitleAllowance)
        }
    }

    @Test func theMessageSaysWhyThereIsNothing() {
        #expect(layout(.missing).message == "Codex has not\nrun on this Mac")
        #expect(layout(.empty).message == "No usage data")
        #expect(layout(usage, session: false, weekly: false).message == "No usage data")
        #expect(layout(usage).message == nil)
    }
}
