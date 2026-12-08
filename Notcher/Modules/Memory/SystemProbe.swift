//
//  SystemProbe.swift
//  Notcher
//
//  Reads memory, swap, disk, who is using the memory, and the AI jobs running
//  on this Mac.
//
//  Everything here is a plain function that runs off the main thread and
//  returns values; `JobTracker` adds what can only be known by watching a job
//  from one reading to the next.
//

import Darwin
import Foundation
import SwiftUI

/// A process worth showing as a job: a recognised AI tool, or some other
/// command-line process using a lot of memory.
struct MonitorJob: Identifiable, Sendable, Equatable {
    enum Tint: String, Sendable {
        case purple, teal, blue, orange, green, mint, pink, yellow, gray

        var color: Color {
            switch self {
            case .purple: return .purple
            case .teal:   return .teal
            case .blue:   return .blue
            case .orange: return .orange
            case .green:  return .green
            case .mint:   return .mint
            case .pink:   return .pink
            case .yellow: return .yellow
            case .gray:   return .gray
            }
        }
    }

    enum Activity: Sendable, Equatable {
        /// Not watched for long enough to say.
        case unknown
        case working
        case idle
    }

    /// Tools that can be asked about themselves over their own local port.
    enum Service: Sendable, Equatable {
        case none
        case comfyUI
    }

    /// Idle for this long, a job is flagged as a candidate for stopping.
    static let idleWarningMinutes = 30

    /// Process id.
    let id: Int32
    let name: String
    /// A name of ten characters or fewer, for the notch's narrow columns.
    let shortName: String
    /// What it is doing, in a sentence, for the menu.
    var detail: String
    /// The same in a couple of words, for the notch.
    var shortDetail: String
    let memGB: Double
    /// 0...1 when the job reports it.
    var progress: Double?
    let tint: Tint
    /// True for a recognised tool, false for "some other process using a lot of memory".
    let isKnown: Bool

    /// How long the process has been running, e.g. "16 h 40 min".
    let uptime: String
    let uptimeMinutes: Int
    /// When the process started, in seconds since 1970. With the process id,
    /// this says which process the job is, even after the id is reused.
    let startedAt: UInt64?
    /// The port in its command line (`--port 8188`), if it gives one.
    var declaredPort: Int?
    var service: Service = .none
    /// True when the tool serves a page worth opening in a browser.
    var hasWebUI = false
    /// The app that launched it, when that is not the job itself.
    var startedBy: String?

    // Filled in by `JobTracker`, which watches jobs from one reading to the next.
    var activity: Activity = .unknown
    var idleMinutes: Int?
    /// Rounded to the nearest 5, so a busy job does not redraw on every reading.
    var cpuPercent: Int?
    /// The TCP port it listens on.
    var port: Int?
    /// A second sentence for the menu, e.g. what its queue holds.
    var note: String?

    /// The tool's own page, when it has one and is listening.
    var webURL: URL? {
        guard hasWebUI, let port else { return nil }
        return URL(string: "http://127.0.0.1:\(port)")
    }

    /// True when the tool can drop its loaded models without quitting.
    var canFreeMemory: Bool { service == .comfyUI && port != nil }

    /// Idle long enough to be worth stopping.
    var isIdleLong: Bool { activity == .idle && (idleMinutes ?? 0) >= Self.idleWarningMinutes }
}

/// Memory used by one app and everything it launched.
struct MemoryGroup: Identifiable, Sendable, Equatable {
    let name: String
    let gb: Double
    /// Set for AI jobs, which are drawn in their own colour.
    let tint: MonitorJob.Tint?

    var id: String { name }
}

/// What each tool looks like in the process list. First match wins.
/// Add a line here to teach the monitor a new tool.
enum KnownJobs {
    struct Entry: Sendable {
        let pattern: String
        let name: String
        /// Shown in the notch, where a column fits about ten characters.
        let short: String
        let tint: MonitorJob.Tint
        /// The tool serves a page in the browser on the port it listens on.
        var webUI = false
        var service: MonitorJob.Service = .none
    }

    static let all: [Entry] = [
        Entry(pattern: "mflux-train", name: "Face training", short: "Training", tint: .purple),
        Entry(pattern: "mflux-upscale", name: "Upscaling frames", short: "Upscale", tint: .teal),
        Entry(pattern: "mflux-generate", name: "Still image", short: "Still", tint: .blue),
        Entry(pattern: "main.py --port 8188", name: "Video engine (ComfyUI)", short: "ComfyUI", tint: .orange,
              webUI: true, service: .comfyUI),
        Entry(pattern: "animate.py", name: "Video render", short: "Render", tint: .orange),
        Entry(pattern: "/voice/Applio/", name: "Voice (Applio)", short: "Applio", tint: .green, webUI: true),
        Entry(pattern: "train_voice", name: "Voice training", short: "Voice", tint: .green),
        Entry(pattern: "convert_voice", name: "Voice conversion", short: "Voice", tint: .green),
        Entry(pattern: "build_dialogue", name: "Voice conversion", short: "Voice", tint: .green),
        Entry(pattern: "tts_lines.py", name: "Text to speech", short: "TTS", tint: .mint),
        Entry(pattern: "/voice/piper/", name: "Piper voice", short: "Piper", tint: .mint),
        Entry(pattern: "split_speakers", name: "Speaker splitting", short: "Speakers", tint: .mint),
        Entry(pattern: "clean_speech", name: "Speech cleaning", short: "Cleaning", tint: .mint),
        Entry(pattern: "face_check.py", name: "Face matching", short: "Face match", tint: .pink),
        // Chat models. Ollama keeps each loaded model in its own "runner"
        // process, which is where the memory is; stopping that unloads the
        // model and leaves the server running.
        Entry(pattern: "ollama runner", name: "Ollama model", short: "Model", tint: .yellow),
        Entry(pattern: "ollama", name: "Ollama", short: "Ollama", tint: .yellow),
        Entry(pattern: "llama-server", name: "llama.cpp server", short: "llama.cpp", tint: .yellow, webUI: true),
        Entry(pattern: "mlx_lm", name: "MLX model", short: "MLX", tint: .yellow),
    ]

    /// Any other command-line process using at least this much memory is
    /// listed as a job too, so nothing big hides. Ordinary apps are not: they
    /// appear in the by-app breakdown instead.
    static let otherJobThresholdGB = 4.0
}

/// One reading of the whole system.
struct SystemSnapshot: Sendable, Equatable {
    var totalGB = 0.0
    var usedGB = 0.0
    var swapGB = 0.0
    /// 1 normal, 2 tight, 4 critical.
    var pressure = 1
    var diskFreeGB = 0.0
    var diskTotalGB = 0.0
    var jobs: [MonitorJob] = []
    /// Who is using the memory, biggest first.
    var groups: [MemoryGroup] = []

    var freeGB: Double { max(0, totalGB - usedGB) }
    var usedFraction: Double { totalGB > 0 ? min(1, usedGB / totalGB) : 0 }
    /// Memory in use as it is shown: a whole percent.
    var usedPercent: Int { Int((usedFraction * 100).rounded()) }
    var diskUsedFraction: Double { diskTotalGB > 0 ? min(1, max(0, 1 - diskFreeGB / diskTotalGB)) : 0 }
    var pressureText: String { pressure >= 4 ? "Critical" : pressure >= 2 ? "Tight" : "Fine" }

    var pressureColor: Color {
        pressure >= 4 ? .notchAlert : pressure >= 2 ? .notchAmber : .notchTeal
    }
}

enum SystemProbe {
    /// A full reading, plus each job's total CPU time so far (nanoseconds), from
    /// which `JobTracker` works out how busy it is.
    struct Reading: Sendable {
        var snapshot: SystemSnapshot
        var cpuTime: [Int32: UInt64]
    }

    /// Take a full reading. Spawns `ps` and makes a couple of thousand cheap
    /// syscalls, so call it off the main thread. Give it a recent `disk`
    /// reading to use that instead of taking another.
    static func reading(disk known: (free: Double, total: Double)? = nil) -> Reading {
        let mem = memory()
        let disk = known ?? disk()
        let scan = scanProcesses(usedGB: mem.used)
        // To a tenth of a gigabyte, the finest anything is shown at, so two
        // readings that would draw the same compare as equal.
        let snapshot = SystemSnapshot(
            totalGB: mem.total,
            usedGB: tenths(mem.used),
            swapGB: tenths(swap()),
            pressure: pressureLevel(),
            diskFreeGB: tenths(disk.free),
            diskTotalGB: disk.total,
            jobs: scan.jobs,
            groups: scan.groups
        )
        return Reading(snapshot: snapshot, cpuTime: scan.cpuTime)
    }

    static func tenths(_ value: Double) -> Double { (value * 10).rounded() / 10 }

    // MARK: System readings

    static func memory() -> (total: Double, used: Double) {
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (total / 1_073_741_824, 0) }

        let page = Double(getpagesize())
        // Same idea as Activity Monitor's "Memory Used": app memory + wired + compressed.
        let app = Double(stats.internal_page_count) - Double(stats.purgeable_count)
        let used = (app + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page
        return (total / 1_073_741_824, min(total, max(0, used)) / 1_073_741_824)
    }

    static func swap() -> Double {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0
            ? Double(usage.xsu_used) / 1_073_741_824 : 0
    }

    static func pressureLevel() -> Int {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : 1
    }

    /// Free space counts what macOS can clear on demand, which takes it tens
    /// of milliseconds to add up.
    static func disk() -> (free: Double, total: Double) {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (
            Double(values?.volumeAvailableCapacityForImportantUsage ?? 0) / 1e9,
            Double(values?.volumeTotalCapacity ?? 0) / 1e9
        )
    }

    /// Real memory use of a process (including graphics memory) and the CPU
    /// time it has used so far. Nil for processes this user may not inspect,
    /// which is most of the system's own.
    static func usage(_ pid: Int32) -> (memGB: Double, cpuNanoseconds: UInt64)? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard result == 0 else { return nil }
        // CPU times come back in Mach time units, which are not nanoseconds on
        // Apple silicon.
        let ticks = info.ri_user_time &+ info.ri_system_time
        let nanoseconds = ticks &* UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
        return (Double(info.ri_phys_footprint) / 1_073_741_824, nanoseconds)
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// When a process started, in seconds since 1970. Nil once it has ended.
    static func startTime(_ pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }

    /// The file a process's output goes to, when it was started with its
    /// output sent to one (`tool > tool.log`). Nil for a terminal, a pipe or
    /// nowhere.
    static func outputFile(_ pid: Int32) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, STDOUT_FILENO, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvip.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty || path.hasPrefix("/dev/") ? nil : path
    }

    /// Full path of a process's executable, or "" when it cannot be read.
    static func executablePath(_ pid: Int32) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : ""
    }

    /// The process macOS holds responsible for `pid` — the app a helper, a
    /// web page or a virtual machine belongs to. This is what Activity Monitor
    /// groups by. The call is not in the public headers, so it is looked up by
    /// name and its absence is tolerated.
    static func responsiblePid(_ pid: Int32) -> Int32 {
        guard let responsible else { return pid }
        let owner = responsible(pid)
        return owner > 0 ? owner : pid
    }

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
    private static let responsible: ResponsibleFunction? = {
        // RTLD_DEFAULT
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }()

    /// TCP ports a process is listening on, lowest first.
    static func listeningPorts(_ pid: Int32) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }

        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride)
        let used = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, size)
        }
        guard used > 0 else { return [] }

        var ports = Set<Int>()
        for descriptor in descriptors.prefix(Int(used) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let got = proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info,
                                     Int32(MemoryLayout<socket_fdinfo>.size))
            guard got == MemoryLayout<socket_fdinfo>.size, info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            // Stored in network byte order.
            let port = Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian)
            if port > 0 { ports.insert(port) }
        }
        return ports.sorted()
    }

    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size))
        guard size > 0 else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    // MARK: Progress from logs

    static func tail(_ path: String, bytes: Int = 6000) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    /// Last "123/2000 [" style counter in a log; prefers the counter with the biggest total.
    static func progress(inLog path: String, minTotal: Int = 2) -> (done: Int, total: Int)? {
        let text = tail(path)
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)/(\d+) \["#) else { return nil }
        var best: (Int, Int)?
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text),
                  let done = Int(text[a]), let total = Int(text[b]), total >= minTotal else { continue }
            if best == nil || total >= best!.1 { best = (done, total) }
        }
        return best
    }

    // MARK: Processes

    struct ProcessScan {
        var jobs: [MonitorJob] = []
        var groups: [MemoryGroup] = []
        var cpuTime: [Int32: UInt64] = [:]
    }

    /// One line of `ps` output. The command stays as bytes: there are several
    /// hundred of them every few seconds, and searching them as Swift strings
    /// took longer than everything else in a reading put together.
    private struct ProcessRow {
        let pid: Int32
        let parent: Int32
        let etime: String
        let command: Range<Int>
    }

    /// Parse `ps -axo pid=,ppid=,etime=,command=` output.
    private static func parseRows(_ bytes: UnsafeBufferPointer<UInt8>) -> [ProcessRow] {
        var rows: [ProcessRow] = []
        rows.reserveCapacity(1024)
        let space = UInt8(ascii: " ")
        var lineStart = 0

        func number(_ index: inout Int, _ end: Int) -> Int32? {
            while index < end, bytes[index] == space { index += 1 }
            var value: Int32 = 0
            var digits = 0
            while index < end, bytes[index] >= 48, bytes[index] <= 57 {
                value = value &* 10 &+ Int32(bytes[index] - 48)
                index += 1
                digits += 1
            }
            return digits > 0 ? value : nil
        }

        for index in 0...bytes.count where index == bytes.count || bytes[index] == UInt8(ascii: "\n") {
            defer { lineStart = index + 1 }
            guard index > lineStart else { continue }

            var cursor = lineStart
            guard let pid = number(&cursor, index), let parent = number(&cursor, index) else { continue }
            while cursor < index, bytes[cursor] == space { cursor += 1 }
            let etimeStart = cursor
            while cursor < index, bytes[cursor] != space { cursor += 1 }
            let etime = String(decoding: UnsafeBufferPointer(rebasing: bytes[etimeStart..<cursor]), as: UTF8.self)
            while cursor < index, bytes[cursor] == space { cursor += 1 }
            guard cursor < index else { continue }

            rows.append(ProcessRow(pid: pid, parent: parent, etime: etime, command: cursor..<index))
        }
        return rows
    }

    private static let knownPatterns: [[UInt8]] = KnownJobs.all.map { Array($0.pattern.utf8) }

    /// The first known tool whose pattern appears in a command.
    private static func knownJob(in bytes: UnsafeBufferPointer<UInt8>, _ command: Range<Int>) -> KnownJobs.Entry? {
        guard let base = bytes.baseAddress else { return nil }
        for (index, pattern) in knownPatterns.enumerated()
        where memmem(base + command.lowerBound, command.count, pattern, pattern.count) != nil {
            return KnownJobs.all[index]
        }
        return nil
    }

    /// One pass over the process list: the AI jobs, and memory added up by
    /// the app responsible for it.
    static func scanProcesses(usedGB: Double) -> ProcessScan {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,ppid=,etime=,command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return ProcessScan() }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return output.withUnsafeBytes { raw in
            scan(raw.bindMemory(to: UInt8.self), usedGB: usedGB)
        }
    }

    /// Commands that merely launched a job, wrap one, or mention one — a
    /// shell, a search, an editor with the script open — are not the job.
    static let bystanders: Set<String> = [
        "zsh", "bash", "sh", "fish", "grep", "pgrep", "rg", "ssh", "tail", "less", "more", "cat",
        "vim", "nvim", "nano", "sudo", "nohup", "caffeinate", "env", "time", "timeout", "watch",
    ]

    /// A tool started through a wrapper (`uv run tool`, say) appears twice:
    /// the wrapper's command line names the tool too. Of such a parent and
    /// child, keep the one holding the memory.
    static func withoutWrappers(_ jobs: [MonitorJob], parents: [Int32: Int32]) -> [MonitorJob] {
        let byPid = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var dropped = Set<Int32>()
        for job in jobs {
            guard let parent = parents[job.id].flatMap({ byPid[$0] }), parent.name == job.name else { continue }
            dropped.insert(parent.memGB > job.memGB ? job.id : parent.id)
        }
        return jobs.filter { !dropped.contains($0.id) }
    }

    /// The port a command says it serves on: `--port 8188` or `--port=8188`.
    static func declaredPort(in command: String) -> Int? {
        guard let range = command.range(of: #"--port[ =](\d+)"#, options: .regularExpression) else { return nil }
        return Int(command[range].drop { !$0.isNumber })
    }

    private static func scan(_ bytes: UnsafeBufferPointer<UInt8>, usedGB: Double) -> ProcessScan {
        let rows = parseRows(bytes)

        var scan = ProcessScan()
        var memory: [Int32: Double] = [:]
        memory.reserveCapacity(rows.count)
        var cpuTimes: [Int32: UInt64] = [:]
        var paths: [Int32: String] = [:]
        func path(_ pid: Int32) -> String {
            if let known = paths[pid] { return known }
            let found = executablePath(pid)
            paths[pid] = found
            return found
        }

        for row in rows {
            guard let used = usage(row.pid) else { continue }
            memory[row.pid] = used.memGB
            cpuTimes[row.pid] = used.cpuNanoseconds
        }

        // Jobs: recognised tools first.
        for row in rows {
            guard let memGB = memory[row.pid], let known = knownJob(in: bytes, row.command) else { continue }

            let command = String(decoding: UnsafeBufferPointer(rebasing: bytes[row.command]), as: UTF8.self)
            let first = command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let executable = (first as NSString).lastPathComponent.replacingOccurrences(of: "-", with: "")
            if bystanders.contains(executable) { continue }

            let elapsed = pretty(row.etime)
            var progressValue: Double?
            var detail = "running " + elapsed
            var shortDetail = shortDuration(minutes: minutes(row.etime))

            if known.pattern == "mflux-train",
               let range = command.range(of: #"--config (.*train\.json)"#, options: .regularExpression) {
                var config = String(command[range]).replacingOccurrences(of: "--config ", with: "")
                if !config.hasPrefix("/"), let dir = workingDirectory(row.pid) { config = dir + "/" + config }
                let log = (config as NSString).deletingLastPathComponent + "/train.log"
                if let found = progress(inLog: log, minTotal: 100) {
                    progressValue = Double(found.done) / Double(found.total)
                    detail = "step \(found.done) of \(found.total) · " + elapsed
                    shortDetail = "\(found.done)/\(found.total)"
                }
            } else if known.service == .comfyUI, let log = outputFile(row.pid) {
                if let found = progress(inLog: log), found.done < found.total {
                    progressValue = Double(found.done) / Double(found.total)
                    detail = "step \(found.done) of \(found.total) · " + elapsed
                    shortDetail = "step \(found.done)/\(found.total)"
                }
            }

            scan.jobs.append(MonitorJob(
                id: row.pid, name: known.name, shortName: known.short, detail: detail, shortDetail: shortDetail,
                memGB: tenths(memGB), progress: progressValue, tint: known.tint, isKnown: true,
                uptime: elapsed, uptimeMinutes: minutes(row.etime),
                startedAt: startTime(row.pid), declaredPort: declaredPort(in: command),
                service: known.service, hasWebUI: known.webUI,
                startedBy: launcherName(of: row.pid, path: path)
            ))
        }

        let parents = Dictionary(rows.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
        scan.jobs = withoutWrappers(scan.jobs, parents: parents)

        // Any other command-line process using a lot of memory, so nothing big
        // hides. Apps are left to the breakdown below.
        let knownPids = Set(scan.jobs.map(\.id))
        let me = getpid()
        for row in rows where !knownPids.contains(row.pid) && row.pid != me {
            guard let memGB = memory[row.pid], memGB >= KnownJobs.otherJobThresholdGB else { continue }
            let executable = path(row.pid)
            guard !executable.isEmpty, appBundleName(executable) == nil, !isSystemPath(executable) else { continue }
            let elapsed = pretty(row.etime)
            let name = (executable as NSString).lastPathComponent
            scan.jobs.append(MonitorJob(
                id: row.pid, name: name, shortName: name,
                detail: "running " + elapsed, shortDetail: shortDuration(minutes: minutes(row.etime)),
                memGB: tenths(memGB), progress: nil, tint: .gray, isKnown: false,
                uptime: elapsed, uptimeMinutes: minutes(row.etime),
                startedAt: startTime(row.pid),
                startedBy: launcherName(of: row.pid, path: path)
            ))
        }
        scan.jobs.sort { $0.memGB > $1.memGB }

        // Memory by app. A job and everything it spawned count as the job;
        // everything else counts towards the app macOS holds responsible.
        let jobs = Dictionary(scan.jobs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func owningJob(_ pid: Int32) -> MonitorJob? {
            var current = pid
            for _ in 0..<8 {
                if let job = jobs[current] { return job }
                guard let parent = parents[current], parent > 1 else { return nil }
                current = parent
            }
            return nil
        }

        var totals: [String: (gb: Double, tint: MonitorJob.Tint?)] = [:]
        // Many processes share one responsible app, so name each app once.
        var names: [Int32: String] = [:]
        for row in rows {
            guard let memGB = memory[row.pid] else { continue }
            if let job = owningJob(row.pid) {
                totals[job.shortName, default: (0, job.tint)].gb += memGB
            } else {
                let owner = responsiblePid(row.pid)
                let name: String
                if let known = names[owner] {
                    name = known
                } else if !path(owner).isEmpty {
                    name = groupName(path(owner))
                    names[owner] = name
                } else {
                    // The app responsible has gone, or cannot be looked at;
                    // the process still has a name of its own.
                    name = groupName(path(row.pid))
                }
                totals[name, default: (0, nil)].gb += memGB
            }
        }

        // What is left is memory this user cannot attribute: the kernel, and
        // the system's own processes.
        let attributed = totals.values.reduce(0) { $0 + $1.gb }
        totals[systemGroupName, default: (0, nil)].gb += max(0, usedGB - attributed)

        scan.groups = totals
            .map { MemoryGroup(name: $0.key, gb: ($0.value.gb * 10).rounded() / 10, tint: $0.value.tint) }
            .filter { $0.gb >= 0.1 }
            .sorted { $0.gb != $1.gb ? $0.gb > $1.gb : $0.name < $1.name }
            .prefix(10)
            .map { $0 }

        // Only jobs are watched for CPU use.
        scan.cpuTime = cpuTimes.filter { jobs[$0.key] != nil }
        return scan
    }

    // MARK: Naming

    static let systemGroupName = "macOS"

    /// The outermost `.app` a path sits in, or nil for a bare executable.
    /// Python installed as a framework lives in a `Python.app`, which is a
    /// packaging detail rather than an app anyone launched.
    static func appBundleName(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let name = (String(path[..<range.lowerBound]) as NSString).lastPathComponent
        return name == "Python" ? nil : name
    }

    static func isSystemPath(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/", "/Library/Apple/"]
            .contains { path.hasPrefix($0) }
    }

    /// The name memory is filed under for an executable at `path`.
    static func groupName(_ path: String) -> String {
        guard !path.isEmpty else { return systemGroupName }

        if let app = appBundleName(path) {
            // Claude Code's command-line sessions run from a bundle named
            // "claude", kept apart from the Claude desktop app.
            if app == "claude", path.contains("/claude-code/") { return "Claude Code" }
            return app
        }
        if isSystemPath(path) { return systemGroupName }

        let name = (path as NSString).lastPathComponent
        if name.lowercased().hasPrefix("python") { return "Python" }
        if name == "node" { return "Node" }
        return name
    }

    /// The app that launched a job, when macOS holds another process
    /// responsible for it.
    private static func launcherName(of pid: Int32, path: (Int32) -> String) -> String? {
        let owner = responsiblePid(pid)
        guard owner != pid else { return nil }
        let name = groupName(path(owner))
        return name == systemGroupName ? nil : name
    }

    // MARK: Durations

    /// Minutes in a `ps` elapsed time: "01-02:03:04", "02:03:04" or "03:04".
    static func minutes(_ etime: String) -> Int {
        let dayRest = etime.split(separator: "-")
        let clock = (dayRest.last ?? "").split(separator: ":").compactMap { Int($0) }
        let days = dayRest.count == 2 ? Int(dayRest[0]) ?? 0 : 0
        let hours = clock.count == 3 ? clock[0] : 0
        let minutes = clock.count >= 2 ? clock[clock.count - 2] : 0
        return days * 1440 + hours * 60 + minutes
    }

    /// "01-02:03:04" / "02:03:04" / "03:04" → "26 h 3 min".
    static func pretty(_ etime: String) -> String {
        longDuration(minutes: minutes(etime))
    }

    /// "26 h 3 min", "14 min", "just started".
    static func longDuration(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        return hours > 0 ? "\(hours) h \(rest) min" : rest > 0 ? "\(rest) min" : "just started"
    }

    /// One unit, for the notch: "3 d", "13 h", "45 min", "<1 min".
    static func shortDuration(minutes: Int) -> String {
        if minutes >= 2880 { return "\(minutes / 1440) d" }
        if minutes >= 60 { return "\(minutes / 60) h" }
        return minutes >= 1 ? "\(minutes) min" : "<1 min"
    }
}
