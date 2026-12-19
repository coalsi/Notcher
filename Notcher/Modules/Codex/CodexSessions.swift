//
//  CodexSessions.swift
//  Notcher
//
//  Finds Codex's newest usage record among its session files.
//
//  Codex keeps one file per session under ~/.codex/sessions/<year>/<month>/<day>/,
//  one line of JSON per event, and adds a usage record after each reply. A
//  session can run for days and its file can reach hundreds of megabytes, so
//  only the end of a file is read, and only when the file has changed.
//
//  The files also hold the whole conversation. Only lines that are usage
//  records are decoded, and nothing else in them is kept, logged or shown.
//  Codex's sign-in file is never opened.
//

import Foundation

/// Reading usage records out of one session file.
enum CodexSessionFile {
    /// The bytes every usage record contains. A record quoted in conversation
    /// is stored inside a string, with its quotes escaped, so it does not match.
    private static let marker = Data(#""rate_limits":{"#.utf8)
    private static let lineBreak = UInt8(ascii: "\n")

    /// The usage record on one line of a session file, if that is what the line is.
    static func reading(fromLine line: Data) -> CodexReading? {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              event["type"] as? String == "event_msg",
              let payload = event["payload"] as? [String: Any],
              payload["type"] as? String == "token_count",
              let limits = payload["rate_limits"] as? [String: Any],
              let takenAt = (event["timestamp"] as? String).flatMap(time)
        else { return nil }

        let primary = window(limits["primary"])
        let secondary = window(limits["secondary"])
        guard primary != nil || secondary != nil else { return nil }

        let credits = (limits["credits"] as? [String: Any]).map {
            CodexCredits(
                hasCredits: $0["has_credits"] as? Bool ?? false,
                unlimited: $0["unlimited"] as? Bool ?? false,
                balance: $0["balance"] as? String
            )
        }
        return CodexReading(
            takenAt: takenAt,
            limitID: limits["limit_id"] as? String,
            primary: primary,
            secondary: secondary,
            plan: limits["plan_type"] as? String,
            credits: credits
        )
    }

    private static func window(_ value: Any?) -> CodexWindow? {
        guard let window = value as? [String: Any],
              let used = window["used_percent"] as? Double,
              let minutes = window["window_minutes"] as? Int
        else { return nil }
        let resets = (window["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
        return CodexWindow(usedPercent: used, windowMinutes: minutes, resetsAt: resets)
    }

    private static func time(_ string: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string))
            ?? (try? Date.ISO8601FormatStyle().parse(string))
    }

    /// The account's newest usage record in a session file.
    ///
    /// Looks at the end of the file first, `firstLook` bytes of it, and further
    /// back only if no record is there: a single line holding a pasted picture
    /// can run to megabytes. Gives up at `furthestLook`.
    static func lastReading(
        in file: URL, firstLook: Int = 256 * 1024, furthestLook: Int = 16 * 1024 * 1024
    ) -> CodexReading? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > 0 else { return nil }
        let size = Int(clamping: end)

        var look = min(firstLook, size)
        while true {
            guard (try? handle.seek(toOffset: UInt64(size - look))) != nil,
                  let tail = try? handle.read(upToCount: look)
            else { return nil }

            if let reading = lastReading(inTail: tail, isWholeFile: look == size) { return reading }
            guard look < size, look < furthestLook else { return nil }
            look = min(look * 4, size, furthestLook)
        }
    }

    /// The last usage record for the account among the whole lines of `tail`,
    /// the end of a file.
    private static func lastReading(inTail tail: Data, isWholeFile: Bool) -> CodexReading? {
        // Unless this is the whole file, its first line is most likely cut off
        // at the front. Leave that one for a longer look.
        var start = tail.startIndex
        if !isWholeFile {
            guard let firstBreak = tail.firstIndex(of: lineBreak) else { return nil }
            start = tail.index(after: firstBreak)
        }

        var end = tail.endIndex
        while start < end, let found = tail.range(of: marker, options: .backwards, in: start..<end) {
            let lineStart = tail[start..<found.lowerBound].lastIndex(of: lineBreak).map { tail.index(after: $0) } ?? start
            let lineEnd = tail[found.upperBound...].firstIndex(of: lineBreak) ?? tail.endIndex
            if let reading = reading(fromLine: tail[lineStart..<lineEnd]), reading.isAccountLimit {
                return reading
            }
            end = lineStart
        }
        return nil
    }
}

/// Keeps track of Codex's session files and reports the newest usage record
/// in them.
actor CodexSessionScanner {
    /// Where Codex keeps its sessions.
    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    private struct Session {
        let file: URL
        let modified: Date
        let size: Int
    }

    private let folder: URL
    private let days: Int
    private let files: Int
    /// What each session held when it was last read, and the state the file was
    /// in then. A file in the same state is not read again.
    private var known: [URL: (session: Session, reading: CodexReading?)] = [:]

    /// - Parameters:
    ///   - days: How many of the latest day folders to look in. A session's
    ///     file stays in the folder of the day it began.
    ///   - files: How many of the sessions used last to read.
    init(folder: URL = CodexSessionScanner.defaultFolder, days: Int = 31, files: Int = 5) {
        self.folder = folder
        self.days = days
        self.files = files
    }

    func latest() -> CodexUsage {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            known = [:]
            return .missing
        }

        var current: [URL: (session: Session, reading: CodexReading?)] = [:]
        for session in recentSessions() {
            if let before = known[session.file],
               before.session.modified == session.modified, before.session.size == session.size {
                current[session.file] = before
            } else {
                current[session.file] = (session, CodexSessionFile.lastReading(in: session.file))
            }
        }
        known = current

        // Several sessions can be open at once; whichever heard from Codex
        // last has the newest word on the limits.
        guard let newest = current.values.compactMap(\.reading).max(by: { $0.takenAt < $1.takenAt }) else {
            return .empty
        }
        return .reading(newest)
    }

    /// The sessions used last, out of the latest days Codex has folders for.
    private func recentSessions() -> [Session] {
        var sessions: [Session] = []
        var daysLeft = days

        search: for year in subfolders(of: folder) {
            for month in subfolders(of: year) {
                for day in subfolders(of: month) {
                    guard daysLeft > 0 else { break search }
                    daysLeft -= 1
                    sessions += sessionFiles(in: day)
                }
            }
        }
        return Array(sessions.sorted { $0.modified > $1.modified }.prefix(files))
    }

    /// Latest first. The folders are named by number: year, month, day.
    private func subfolders(of folder: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
        )) ?? []
        return contents
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
    }

    private func sessionFiles(in day: URL) -> [Session] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: day, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )) ?? []
        return contents.compactMap { file in
            guard file.pathExtension == "jsonl",
                  let values = try? file.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate,
                  let size = values.fileSize
            else { return nil }
            return Session(file: file, modified: modified, size: size)
        }
    }
}
