//
//  Log.swift
//  Notcher
//
//  File-backed logging with crash/signal capture.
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
    var buf = [CChar](repeating: 0, count: 16)
    buf.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return }
        var v = value < 0 ? -value : value
        var idx = 13
        if v == 0 {
            base[idx] = 0x30 // '0'
            idx -= 1
        } else {
            while v > 0 && idx >= 0 {
                base[idx] = CChar(0x30 + (v % 10))
                v /= 10
                idx -= 1
            }
        }
        if value < 0 && idx >= 0 {
            base[idx] = 0x2D // '-'
            idx -= 1
        }
        base[14] = 0
        signalSafeWrite(base.advanced(by: idx + 1))
    }
}

private func notcherSignalHandler(_ signal: Int32) {
    // Async-signal-safe only: POSIX write() with pre-composed strings.
    // No allocation, no ObjC runtime, no locks.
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
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Notcher")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs
    }()

    static let fileURL: URL = directory.appendingPathComponent("notcher.log")

    /// Serializes writes so concurrent callers cannot interleave partial lines.
    private let queue = DispatchQueue(label: "com.notcher.app.log")

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    // MARK: Setup

    func install() {
        rotateIfNeeded()

        Self.fileURL.path.withCString { cPath in
            signalLogFd = Darwin.open(cPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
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
            guard let data = entry.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: Self.fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: Self.fileURL)
            }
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

    private func rotateIfNeeded() {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: Self.fileURL.path),
              let size = attrs[.size] as? UInt64, size > Self.maxLogSize else { return }
        let previous = Self.directory.appendingPathComponent("notcher.previous.log")
        try? fm.removeItem(at: previous)
        try? fm.moveItem(at: Self.fileURL, to: previous)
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
