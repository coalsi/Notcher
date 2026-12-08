//
//  Log.swift
//  Notcher
//
//  File-backed logging with crash/signal capture.
//
//  The file is capped: past 2 MB it becomes `notcher.previous.log` and a new
//  one is started, whether that happens at launch or weeks into a run.
//
//  A crash is written to the log by a signal handler, which can also start
//  Notcher again with a flag (`runOnCrash`) to undo what must not outlive it.
//

import Foundation
import AppKit
import os.log

// MARK: - Signal handling (file scope for C interop)

/// File descriptor kept open for async-signal-safe writes from the signal handler.
/// Set once during `Log.install()` and never closed until process exit.
nonisolated(unsafe) private var signalLogFd: Int32 = -1

/// Async-signal-safe: write a C string to the open fd.
private func signalSafeWrite(_ s: UnsafePointer<CChar>) {
    guard signalLogFd >= 0 else { return }
    var len = 0
    while s[len] != 0 { len += 1 }
    _ = Darwin.write(signalLogFd, s, len)
}

/// Async-signal-safe: write the decimal representation of an Int32.
private func signalSafeWriteInt(_ value: Int32) {
    // Ten digits, a sign and the terminator, on the stack.
    var text: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)
        = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &text) { bytes in
        let digits = bytes.bindMemory(to: CChar.self)
        guard let base = digits.baseAddress else { return }
        var index = digits.count - 1
        var rest = value.magnitude
        repeat {
            index -= 1
            digits[index] = CChar(0x30 + rest % 10)
            rest /= 10
        } while rest > 0
        if value < 0 {
            index -= 1
            digits[index] = 0x2D // '-'
        }
        signalSafeWrite(base + index)
    }
}

/// What a crash starts as it goes down, and the environment to start it in,
/// as `posix_spawn` takes them. Built ahead by `Log.runOnCrash`, because the
/// handler can allocate nothing.
nonisolated(unsafe) private var crashCommand: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
nonisolated(unsafe) private var crashEnvironment: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?

private func notcherSignalHandler(_ signal: Int32) {
    // Async-signal-safe only: write() and posix_spawn() with arguments made
    // beforehand. No allocation, no ObjC runtime, no locks.
    signalSafeWrite("\n================== FATAL SIGNAL ==================\n")
    signalSafeWrite("Signal: ")
    switch signal {
    case SIGABRT: signalSafeWrite("SIGABRT")
    case SIGSEGV: signalSafeWrite("SIGSEGV")
    case SIGBUS:  signalSafeWrite("SIGBUS")
    case SIGFPE:  signalSafeWrite("SIGFPE")
    case SIGILL:  signalSafeWrite("SIGILL")
    case SIGTRAP: signalSafeWrite("SIGTRAP")
    default:      signalSafeWrite("SIGNAL")
    }
    signalSafeWrite(" (")
    signalSafeWriteInt(signal)
    signalSafeWrite(")\nPID: ")
    signalSafeWriteInt(getpid())
    signalSafeWrite("\n==================================================\n")

    if signalLogFd >= 0 { fsync(signalLogFd) }

    if let command = crashCommand, let path = command[0] {
        var pid: pid_t = 0
        _ = posix_spawn(&pid, path, nil, nil, command, crashEnvironment)
    }

    // Re-raise so the system crash reporter also gets it.
    Darwin.signal(signal, SIG_DFL)
    Darwin.raise(signal)
}

// MARK: - Log

/// Serial file logger. Safe to call from any thread.
final class Log: @unchecked Sendable {
    static let shared = Log()

    enum Level: String {
        case debug = "DEBUG"
        case info  = "INFO"
        case warn  = "WARN"
        case error = "ERROR"
    }

    private static let osLog = OSLog(subsystem: "com.notcher.app", category: "general")
    private static let maxLogSize: UInt64 = 2 * 1024 * 1024 // 2 MB

    private static let directory: URL = {
        // The app logs to ~/Library/Logs/Notcher. Anything else running this
        // code — the unit tests compile it into their own bundle — keeps its
        // lines out of the real log.
        let isApp = Bundle.main.bundleIdentifier == "com.notcher.app"
        let logs = isApp
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Notcher")
            : FileManager.default.temporaryDirectory.appendingPathComponent("NotcherLogs")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs
    }()

    static let fileURL: URL = directory.appendingPathComponent("notcher.log")

    /// Serializes writes so concurrent callers cannot interleave partial lines.
    private let queue = DispatchQueue(label: "com.notcher.app.log")
    /// Size of the log file. Only touched on `queue`.
    private var size: UInt64 = 0

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    // MARK: Crash recovery

    private typealias CStrings = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>

    @MainActor private static var crashCommands: [String: CStrings] = [:]

    /// A nil-terminated C array of C strings. Never freed.
    private static func cStrings(_ strings: [String]) -> CStrings {
        let block = CStrings.allocate(capacity: strings.count + 1)
        for (index, string) in strings.enumerated() { block[index] = strdup(string) }
        block[strings.count] = nil
        return block
    }

    /// Have a crash start Notcher again with `flag` as it goes down, to undo
    /// something that must not outlive the app. Nil: nothing to undo.
    @MainActor
    static func runOnCrash(_ flag: String?) {
        guard let flag, let path = Bundle.main.executablePath else {
            crashCommand = nil
            return
        }
        // Made once and kept: a crash may be reading them.
        if crashEnvironment == nil {
            crashEnvironment = cStrings(ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" })
        }
        if crashCommands[flag] == nil {
            crashCommands[flag] = cStrings([path, flag])
        }
        crashCommand = crashCommands[flag]
    }

    // MARK: Setup

    func install() {
        queue.sync {
            let attributes = try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path)
            size = attributes?[.size] as? UInt64 ?? 0
            rotateIfNeeded()
            openSignalDescriptor()
        }

        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGTRAP] {
            Darwin.signal(sig, notcherSignalHandler)
        }

        NSSetUncaughtExceptionHandler { exception in
            Log.shared.log(.error, "Uncaught exception: \(exception.name.rawValue) — \(exception.reason ?? "no reason")")
            Log.shared.log(.error, "Stack:\n\(exception.callStackSymbols.joined(separator: "\n"))")
        }

        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        log(.info, "Notcher v\(version) (\(build)) launched — macOS \(os), PID \(ProcessInfo.processInfo.processIdentifier)")
        log(.info, "Log file: \(Self.fileURL.path)")
    }

    // MARK: Writing

    func log(_ level: Level, _ message: String, file: String = #fileID, line: Int = #line) {
        let stamp = formatter.string(from: Date())
        let entry = "[\(stamp)] [\(level.rawValue)] [\(file):\(line)] \(message)\n"

        os_log("%{public}@", log: Self.osLog, type: level.osType, message)

        queue.async {
            let data = Data(entry.utf8)
            if let handle = try? FileHandle(forWritingTo: Self.fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: Self.fileURL)
            }
            self.size += UInt64(data.count)
            if self.rotateIfNeeded() { self.openSignalDescriptor() }
        }
    }

    /// Block until every queued line has been written.
    ///
    /// Writes are asynchronous, so a process that calls `exit()` straight after
    /// logging loses the tail of its log. Anything that exits deliberately —
    /// the `--register-login-item` install path, for one — must flush first.
    func flush() {
        queue.sync { }
    }

    /// On `queue`. Returns true if the file was moved aside.
    @discardableResult
    private func rotateIfNeeded() -> Bool {
        guard size > Self.maxLogSize else { return false }
        let fm = FileManager.default
        let previous = Self.directory.appendingPathComponent("notcher.previous.log")
        try? fm.removeItem(at: previous)
        try? fm.moveItem(at: Self.fileURL, to: previous)
        size = 0
        return true
    }

    /// On `queue`. Point the crash handler at the current file; after a
    /// rotation the descriptor it had follows the old one.
    private func openSignalDescriptor() {
        let old = signalLogFd
        signalLogFd = Self.fileURL.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        }
        if old >= 0 { Darwin.close(old) }
    }
}

private extension Log.Level {
    var osType: OSLogType {
        switch self {
        case .debug: return .debug
        case .info:  return .info
        case .warn:  return .default
        case .error: return .error
        }
    }
}
