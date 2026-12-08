//
//  MemoryTests.swift
//  NotcherTests
//
//  How the memory widget names, times and tells apart the processes it finds.
//  The processes these tests look at are their own and ones they start.
//

import Foundation
import Testing

private func job(_ pid: Int32, _ name: String, gb: Double) -> MonitorJob {
    MonitorJob(
        id: pid, name: name, shortName: name, detail: "", shortDetail: "", memGB: gb,
        tint: .gray, isKnown: true, uptime: "", uptimeMinutes: 0, startedAt: nil
    )
}

@Suite struct DurationTests {
    @Test func elapsedTimeIsReadInEveryFormPsUses() {
        #expect(SystemProbe.minutes("01-02:03:04") == 1563)
        #expect(SystemProbe.minutes("02:03:04") == 123)
        #expect(SystemProbe.minutes("03:04") == 3)
        #expect(SystemProbe.minutes("") == 0)
    }

    @Test func longFormNamesHoursAndMinutes() {
        #expect(SystemProbe.pretty("01-02:03:04") == "26 h 3 min")
        #expect(SystemProbe.longDuration(minutes: 60) == "1 h 0 min")
        #expect(SystemProbe.longDuration(minutes: 14) == "14 min")
        #expect(SystemProbe.longDuration(minutes: 0) == "just started")
    }

    @Test func shortFormUsesOneUnit() {
        #expect(SystemProbe.shortDuration(minutes: 0) == "<1 min")
        #expect(SystemProbe.shortDuration(minutes: 45) == "45 min")
        #expect(SystemProbe.shortDuration(minutes: 13 * 60 + 59) == "13 h")
        #expect(SystemProbe.shortDuration(minutes: 2879) == "47 h")
        #expect(SystemProbe.shortDuration(minutes: 2880) == "2 d")
    }
}

@Suite struct ProcessNamingTests {
    @Test func anAppIsNamedForItsOutermostBundle() {
        #expect(SystemProbe.appBundleName("/Applications/Xcode.app/Contents/MacOS/Xcode") == "Xcode")
        #expect(SystemProbe.appBundleName(
            "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper") == "Foo")
        #expect(SystemProbe.appBundleName("/opt/homebrew/bin/node") == nil)
    }

    @Test func frameworkPythonIsNotAnApp() {
        let path = "/Library/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python"
        #expect(SystemProbe.appBundleName(path) == nil)
        #expect(SystemProbe.groupName(path) == "Python")
    }

    @Test func memoryIsFiledUnderTheRightName() {
        #expect(SystemProbe.groupName("") == "macOS")
        #expect(SystemProbe.groupName("/usr/sbin/cfprefsd") == "macOS")
        #expect(SystemProbe.groupName("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") == "Finder")
        #expect(SystemProbe.groupName("/opt/homebrew/bin/python3.12") == "Python")
        #expect(SystemProbe.groupName("/opt/homebrew/bin/node") == "Node")
        #expect(SystemProbe.groupName("/usr/local/bin/ollama") == "ollama")
    }

    @Test func claudeCodeIsKeptApartFromTheClaudeApp() {
        #expect(SystemProbe.groupName("/Applications/Claude.app/Contents/MacOS/Claude") == "Claude")
        #expect(SystemProbe.groupName(
            "/Users/someone/Library/Application Support/Claude/claude-code/2.1/claude.app/Contents/MacOS/claude"
        ) == "Claude Code")
    }

    @Test func thePortIsReadFromTheCommandLine() {
        #expect(SystemProbe.declaredPort(in: "python main.py --listen --port 8188") == 8188)
        #expect(SystemProbe.declaredPort(in: "server --port=9000 --verbose") == 9000)
        #expect(SystemProbe.declaredPort(in: "python main.py") == nil)
        #expect(SystemProbe.declaredPort(in: "tool --portal 5") == nil)
        #expect(SystemProbe.declaredPort(in: "tool --port auto") == nil)
    }
}

@Suite struct WrapperTests {
    @Test func ofAWrapperAndItsToolTheOneHoldingTheMemoryStays() {
        let jobs = [job(10, "ComfyUI", gb: 0.1), job(11, "ComfyUI", gb: 12)]
        #expect(SystemProbe.withoutWrappers(jobs, parents: [11: 10]).map(\.id) == [11])

        // A tool that forks a small worker keeps its own entry.
        let forked = [job(10, "ComfyUI", gb: 12), job(11, "ComfyUI", gb: 0.3)]
        #expect(SystemProbe.withoutWrappers(forked, parents: [11: 10]).map(\.id) == [10])
    }

    @Test func differentToolsAndUnrelatedProcessesAllStay() {
        let jobs = [job(10, "ComfyUI", gb: 8), job(11, "Ollama", gb: 6), job(12, "ComfyUI", gb: 4)]
        // 11 is 10's child but another tool; 12 has the same name but another parent.
        #expect(SystemProbe.withoutWrappers(jobs, parents: [11: 10, 12: 1]).map(\.id) == [10, 11, 12])
    }
}

@Suite struct ProbeTests {
    @Test func readingsAreRoundedToTenths() {
        #expect(SystemProbe.tenths(1.24) == 1.2)
        #expect(SystemProbe.tenths(12.36) == 12.4)
        #expect(SystemProbe.tenths(0.04) == 0)
    }

    @Test func memoryInUseIsPartOfWhatIsInstalled() {
        let reading = SystemProbe.memory()
        #expect(reading.total > 0)
        #expect(reading.used > 0)
        #expect(reading.used <= reading.total)
    }

    @Test func aRunningProcessHasAStartTimeAndAnEndedOneDoesNot() throws {
        let now = UInt64(Date().timeIntervalSince1970)
        let mine = try #require(SystemProbe.startTime(getpid()))
        #expect(mine <= now)
        #expect(mine > now - 86_400)

        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        #expect(SystemProbe.startTime(ended.processIdentifier) == nil)
    }

    @Test func theFileAProcessWritesToIsFound() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("notcher-\(UUID().uuidString).log")
        #expect(FileManager.default.createFile(atPath: log.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: log) }

        func sleeper(output: Any) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["30"]
            process.standardOutput = output
            try process.run()
            return process
        }

        let toFile = try sleeper(output: FileHandle(forWritingTo: log))
        defer { toFile.terminate() }
        let found = try #require(SystemProbe.outputFile(toFile.processIdentifier))
        #expect(found.hasSuffix(log.lastPathComponent))

        // Output going to a pipe or to nowhere is not a file anyone can read.
        let toPipe = try sleeper(output: Pipe())
        defer { toPipe.terminate() }
        #expect(SystemProbe.outputFile(toPipe.processIdentifier) == nil)

        let toNowhere = try sleeper(output: FileHandle.nullDevice)
        defer { toNowhere.terminate() }
        #expect(SystemProbe.outputFile(toNowhere.processIdentifier) == nil)
    }

    @Test func progressIsTheLastCounterWithTheBiggestTotal() throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("notcher-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }

        try Data("""
        loading 1/1 [done]
         12/2000 [00:10<27:30]
        step 3/8 [=>   ]
         150/2000 [02:05<25:40]
        step 4/8 [==>  ]
        """.utf8).write(to: log)

        let progress = try #require(SystemProbe.progress(inLog: log.path))
        #expect(progress.done == 150)
        #expect(progress.total == 2000)

        #expect(SystemProbe.progress(inLog: "/nowhere/missing.log") == nil)
    }
}

@Suite struct JobTests {
    @Test func aJobIsWorthStoppingOnlyAfterALongIdle() {
        var idle = job(1, "ComfyUI", gb: 10)
        idle.activity = .idle
        idle.idleMinutes = MonitorJob.idleWarningMinutes - 1
        #expect(!idle.isIdleLong)
        idle.idleMinutes = MonitorJob.idleWarningMinutes
        #expect(idle.isIdleLong)

        idle.activity = .working
        #expect(!idle.isIdleLong)
    }

    @Test func aPageAndFreeingMemoryNeedAPort() {
        var comfy = job(1, "ComfyUI", gb: 10)
        comfy.service = .comfyUI
        comfy.hasWebUI = true
        #expect(comfy.webURL == nil)
        #expect(!comfy.canFreeMemory)

        comfy.port = 8188
        #expect(comfy.webURL == URL(string: "http://127.0.0.1:8188"))
        #expect(comfy.canFreeMemory)
    }

    @Test func theNewestComfyHistoryMessageIsFound() {
        let history: [String: Any] = [
            "a": ["status": ["messages": [["execution_start", ["timestamp": 1_000_000]], ["execution_success", ["timestamp": 3_000_000]]]]],
            "b": ["status": ["messages": [["execution_start", ["timestamp": 2_000_000]]]]],
            "c": ["outputs": [:] as [String: Any]],
        ]
        #expect(JobTracker.latestTimestamp(inHistory: history) == Date(timeIntervalSince1970: 3000))
        #expect(JobTracker.latestTimestamp(inHistory: [:]) == nil)
    }

    @Test func aSnapshotSaysHowFullThingsAre() {
        var snapshot = SystemSnapshot()
        #expect(snapshot.usedFraction == 0)
        #expect(snapshot.diskUsedFraction == 0)

        snapshot.totalGB = 64
        snapshot.usedGB = 48
        snapshot.diskTotalGB = 1000
        snapshot.diskFreeGB = 250
        #expect(snapshot.usedFraction == 0.75)
        #expect(snapshot.freeGB == 16)
        #expect(snapshot.diskUsedFraction == 0.75)

        #expect(snapshot.pressureText == "Fine")
        snapshot.pressure = 2
        #expect(snapshot.pressureText == "Tight")
        snapshot.pressure = 4
        #expect(snapshot.pressureText == "Critical")
    }
}
