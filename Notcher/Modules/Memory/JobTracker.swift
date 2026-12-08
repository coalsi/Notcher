//
//  JobTracker.swift
//  Notcher
//
//  Watches jobs from one reading to the next, to say what a single reading
//  cannot: whether a job is working or sitting idle, and for how long.
//
//  Two sources, best first:
//
//  * The tool itself. ComfyUI answers on its own local port with what is in
//    its queue and when its last run finished, which is exact and is known
//    from the moment Notcher starts.
//  * CPU use. A job using next to no CPU between readings is idle. That is
//    only known for as long as Notcher has been watching, so an idle time from
//    this source is a minimum.
//
//  Everything asked of a tool goes to 127.0.0.1 on a port the tool itself is
//  listening on. Nothing leaves this Mac.
//

import Foundation

actor JobTracker {
    private struct CPUSample {
        let nanoseconds: UInt64
        let at: Date
        /// What the reading before this one worked out, for a reading that
        /// follows too closely to measure anything itself.
        var percent: Int?
        var isBusy: Bool?
    }

    private struct PortCheck {
        let port: Int?
        let at: Date
    }

    private struct ComfyState {
        /// Jobs running or waiting. Nil until ComfyUI has answered once.
        var queued: Int?
        var queueCheckedAt = Date.distantPast
        var lastFinished: Date?
        var historyCheckedAt: Date?
    }

    /// At or above this share of one core, a job counts as working.
    private static let busyCPUPercent = 5.0
    /// Readings closer together than this cannot measure CPU use.
    private static let shortestInterval: TimeInterval = 0.5
    /// Readings further apart than this mean nobody was watching — the Mac
    /// slept, or nothing was showing the widget — and say nothing about what
    /// the job did in between.
    private static let longestInterval: TimeInterval = 10

    /// Free disk space is slow to work out and slow to change: it is read
    /// this often, not with every reading.
    private static let diskInterval: TimeInterval = 30

    private var disk: (free: Double, total: Double)?
    private var diskReadAt = Date.distantPast
    private var cpu: [Int32: CPUSample] = [:]
    private var lastBusy: [Int32: Date] = [:]
    private var firstSeen: [Int32: Date] = [:]
    private var ports: [Int32: PortCheck] = [:]
    private var comfy: [Int32: ComfyState] = [:]

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A tool busy rendering can be slow to answer; do not hold a reading up for it.
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// Take a reading and fill in what watching adds.
    func snapshot() async -> SystemSnapshot {
        // `ps` and a couple of thousand syscalls: on a thread of its own, not
        // one of the few that every task in the app shares.
        let knownDisk = Date().timeIntervalSince(diskReadAt) < Self.diskInterval ? disk : nil
        let reading = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: SystemProbe.reading(disk: knownDisk))
            }
        }
        var snapshot = reading.snapshot
        let now = Date()
        if knownDisk == nil {
            disk = (snapshot.diskFreeGB, snapshot.diskTotalGB)
            diskReadAt = now
        }

        for index in snapshot.jobs.indices {
            let pid = snapshot.jobs[index].id
            snapshot.jobs[index] = await enrich(snapshot.jobs[index], cpuTime: reading.cpuTime[pid], now: now)
        }

        forget(except: Set(snapshot.jobs.map(\.id)))
        return snapshot
    }

    // MARK: Enrichment

    private func enrich(_ original: MonitorJob, cpuTime: UInt64?, now: Date) async -> MonitorJob {
        var job = original
        let pid = job.id
        if firstSeen[pid] == nil { firstSeen[pid] = now }

        // CPU since the last reading.
        var isBusy: Bool?
        if let cpuTime {
            var sample = CPUSample(nanoseconds: cpuTime, at: now)
            if let last = cpu[pid], cpuTime >= last.nanoseconds {
                let seconds = now.timeIntervalSince(last.at)
                if seconds < Self.shortestInterval {
                    // Too soon to measure: stand by the last reading's answer.
                    sample = last
                } else if seconds <= Self.longestInterval {
                    let percent = Double(cpuTime - last.nanoseconds) / 1e9 / seconds * 100
                    sample.percent = percent < 2.5 ? 0 : max(5, Int((percent / 5).rounded()) * 5)
                    sample.isBusy = percent >= Self.busyCPUPercent
                } else {
                    // Watching starts over.
                    firstSeen[pid] = now
                    lastBusy[pid] = nil
                }
            }
            cpu[pid] = sample
            job.cpuPercent = sample.percent
            isBusy = sample.isBusy
        }

        // The port, for tools that have one worth knowing.
        if job.hasWebUI || job.service != .none {
            job.port = port(of: pid, preferring: job.declaredPort, now: now)
        }

        // What it is doing.
        var comfyReport: ComfyState?
        if job.service == .comfyUI, let port = job.port {
            comfyReport = await comfyState(pid: pid, port: port, now: now)
        }

        if let queued = comfyReport?.queued {
            if queued > 0 {
                job.activity = .working
                lastBusy[pid] = now
                job.note = queued > 1 ? "Rendering, with \(queued - 1) more queued." : "Rendering."
            } else {
                job.activity = .idle
                // A stale counter in the log would otherwise read as a run in progress.
                job.progress = nil
                let started = now.addingTimeInterval(-Double(job.uptimeMinutes + 1) * 60)
                if let finished = comfyReport?.lastFinished, finished > started {
                    job.idleMinutes = max(0, Int(now.timeIntervalSince(finished) / 60))
                    job.note = "Nothing queued. Last run finished \(Self.describe(finished))."
                } else {
                    job.idleMinutes = job.uptimeMinutes
                    job.note = "Nothing queued, and nothing run since it started."
                }
            }
        } else if job.progress != nil {
            job.activity = .working
            lastBusy[pid] = now
        } else if let isBusy {
            if isBusy {
                job.activity = .working
                lastBusy[pid] = now
            } else {
                job.activity = .idle
                let since = lastBusy[pid] ?? firstSeen[pid] ?? now
                job.idleMinutes = max(0, Int(now.timeIntervalSince(since) / 60))
                if lastBusy[pid] == nil {
                    job.note = "Idle for as long as Notcher has been watching it."
                }
            }
        }

        // Wording.
        switch job.activity {
        case .working:
            if job.progress == nil {
                job.shortDetail = "working"
                job.detail = "Working"
            }
            if let percent = job.cpuPercent, percent > 0 { job.detail += " · \(percent)% CPU" }
            if job.progress == nil { job.detail += " · up " + job.uptime }

        case .idle:
            let minutes = job.idleMinutes ?? 0
            job.shortDetail = minutes >= 1 ? "idle " + SystemProbe.shortDuration(minutes: minutes) : "idle"
            job.detail = (minutes >= 1 ? "Idle for " + SystemProbe.longDuration(minutes: minutes) : "Idle")
                + " · up " + job.uptime

        case .unknown:
            break
        }

        return job
    }

    /// The port a process serves on: the one it was started with, if it is
    /// listening there, otherwise the lowest it listens on. Looked up again
    /// now and then: a server opens its port a little after it starts.
    private func port(of pid: Int32, preferring declared: Int?, now: Date) -> Int? {
        if let check = ports[pid] {
            let age = now.timeIntervalSince(check.at)
            if check.port != nil ? age < 60 : age < 6 { return check.port }
        }
        let listening = SystemProbe.listeningPorts(pid)
        let found = declared.flatMap { listening.contains($0) ? $0 : nil } ?? listening.first
        ports[pid] = PortCheck(port: found, at: now)
        return found
    }

    private func forget(except alive: Set<Int32>) {
        cpu = cpu.filter { alive.contains($0.key) }
        lastBusy = lastBusy.filter { alive.contains($0.key) }
        firstSeen = firstSeen.filter { alive.contains($0.key) }
        ports = ports.filter { alive.contains($0.key) }
        comfy = comfy.filter { alive.contains($0.key) }
    }

    // MARK: ComfyUI

    /// ComfyUI's queue length and the time its last run finished.
    private func comfyState(pid: Int32, port: Int, now: Date) async -> ComfyState {
        var state = comfy[pid] ?? ComfyState()
        let base = "http://127.0.0.1:\(port)"

        // The queue: a tiny answer, asked often while something is running.
        let queueAge = now.timeIntervalSince(state.queueCheckedAt)
        if queueAge >= ((state.queued ?? 0) > 0 ? 3 : 9) {
            let before = state.queued
            if let url = URL(string: base + "/prompt"),
               let json = await fetchJSON(url) as? [String: Any],
               let info = json["exec_info"] as? [String: Any],
               let remaining = info["queue_remaining"] as? Int {
                state.queued = remaining
                // A run just ended: the history has a new last entry.
                if (before ?? 0) > 0, remaining == 0 { state.historyCheckedAt = nil }
            } else {
                // No answer. What it said last time is no longer known to be
                // true; CPU use decides until it answers again.
                state.queued = nil
            }
            state.queueCheckedAt = now
        }

        // The last finished run: a larger answer, asked rarely and only while idle.
        if state.queued == 0 {
            let stale = state.historyCheckedAt.map { now.timeIntervalSince($0) > 300 } ?? true
            if stale {
                if let url = URL(string: base + "/history?max_items=1"),
                   let json = await fetchJSON(url) as? [String: Any] {
                    state.lastFinished = Self.latestTimestamp(inHistory: json) ?? state.lastFinished
                }
                state.historyCheckedAt = now
            }
        }

        comfy[pid] = state
        return state
    }

    /// The newest timestamp among the status messages of ComfyUI history
    /// entries: `{id: {status: {messages: [[name, {timestamp: ms}], …]}}}`.
    static func latestTimestamp(inHistory history: [String: Any]) -> Date? {
        var latest: Double?
        for entry in history.values {
            guard let status = (entry as? [String: Any])?["status"] as? [String: Any],
                  let messages = status["messages"] as? [[Any]] else { continue }
            for message in messages {
                guard message.count >= 2,
                      let fields = message[1] as? [String: Any],
                      let milliseconds = (fields["timestamp"] as? NSNumber)?.doubleValue else { continue }
                latest = max(latest ?? 0, milliseconds)
            }
        }
        return latest.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    /// Ask ComfyUI to unload its models and free what it is holding, without
    /// quitting it. Returns whether it accepted.
    func freeComfyMemory(port: Int) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/free") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"unload_models": true, "free_memory": true}"#.utf8)
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    private func fetchJSON(_ url: URL) async -> Any? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    // MARK: Wording

    /// "today at 9:12 AM", "yesterday at 7:37 PM", "20 Nov 2026 at 3:05 PM".
    static func describe(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        let text = formatter.string(from: date)
        // "Yesterday at…" reads wrong mid-sentence with a capital.
        if text.hasPrefix("Today") || text.hasPrefix("Yesterday") {
            return text.prefix(1).lowercased() + text.dropFirst()
        }
        return text
    }
}
