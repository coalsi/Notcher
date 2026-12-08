//
//  SystemMonitor.swift
//  Notcher
//
//  Takes a reading every few seconds while something is showing it, and
//  carries out what the user asks of a job: stop it, open its page, or have it
//  free its memory.
//
//  Polling is subscriber-driven: the notch widget subscribes while it is on
//  screen and the menu page subscribes while it is open, so a hidden module
//  costs nothing.
//

import AppKit
import Darwin
import Foundation

@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    /// Seconds between readings.
    private static let interval: TimeInterval = 3

    @Published private(set) var snapshot = SystemSnapshot()

    private let tracker = JobTracker()
    private var subscribers = Set<UUID>()
    private var pollTask: Task<Void, Never>?
    /// The reading being taken, or the last one taken.
    private var lastRefresh: Task<Void, Never>?

    private init() {}

    // MARK: Subscriptions

    func subscribe() -> UUID {
        let token = UUID()
        subscribers.insert(token)
        if pollTask == nil { startPolling() }
        return token
    }

    func unsubscribe(_ token: UUID) {
        subscribers.remove(token)
        if subscribers.isEmpty {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func startPolling() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    /// Take a reading now. One at a time: a reading asked for while another is
    /// under way waits its turn, so an older one can never land on top of a
    /// newer one.
    func refresh() async {
        let previous = lastRefresh
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let fresh = await self.tracker.snapshot()
            // Publish only real changes, so idle readings do not redraw anything.
            if fresh != self.snapshot { self.snapshot = fresh }
        }
        lastRefresh = task
        await task.value
    }

    // MARK: Acting on jobs

    /// The job with this process id in the latest reading.
    func job(pid: Int32) -> MonitorJob? {
        snapshot.jobs.first { $0.id == pid }
    }

    /// Open a tool's own page in the browser.
    func open(_ job: MonitorJob) {
        guard let url = job.webURL else { return }
        NSWorkspace.shared.open(url)
        Log.shared.log(.info, "Memory: opened \(job.name) at \(url.absoluteString)")
    }

    /// Have a tool drop its loaded models and keep running.
    func freeMemory(_ job: MonitorJob) {
        guard job.canFreeMemory, let port = job.port else { return }
        Task { [weak self] in
            guard let self else { return }
            let accepted = await self.tracker.freeComfyMemory(port: port)
            Log.shared.log(accepted ? .info : .warn,
                           "Memory: asked \(job.name) to free its memory — \(accepted ? "accepted" : "no answer")")
            try? await Task.sleep(for: .seconds(2))
            await self.refresh()
        }
    }

    /// Ask a job to quit (SIGTERM), then re-read once it has had a moment.
    func stop(_ job: MonitorJob) {
        terminate(job)
        refreshSoon()
    }

    /// Stop every recognised AI job. Other apps that merely use a lot of
    /// memory are left alone — they are listed for information, and stopping
    /// them belongs to the per-job button.
    func stopAllKnownJobs() {
        for job in snapshot.jobs where job.isKnown { terminate(job) }
        refreshSoon()
    }

    private func terminate(_ job: MonitorJob) {
        // A reading is a few seconds old. If the job ended in the meantime its
        // process id may already belong to something else, and that something
        // must not be the one that gets the signal.
        guard SystemProbe.startTime(job.id) == job.startedAt else {
            Log.shared.log(.info, "Memory: \(job.name) (pid \(job.id)) had already ended — nothing sent")
            return
        }
        if kill(job.id, SIGTERM) == 0 {
            Log.shared.log(.info, "Memory: sent SIGTERM to \(job.name) (pid \(job.id))")
        } else {
            Log.shared.log(.warn, "Memory: could not stop \(job.name) (pid \(job.id)): \(String(cString: strerror(errno)))")
        }
    }

    private func refreshSoon() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            await self?.refresh()
        }
    }
}
