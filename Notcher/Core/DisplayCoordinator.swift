//
//  DisplayCoordinator.swift
//  Notcher
//
//  The single owner of display-configuration and sleep/wake notifications.
//
//  Nothing else in the app observes `didChangeScreenParametersNotification`,
//  `willSleepNotification`, or `didWakeNotification`. Several observers each
//  rebuilding windows on one unplug would race one another; funnelling every
//  event through here gives the app exactly one ordered, debounced response.
//

import AppKit
import Combine

@MainActor
final class DisplayCoordinator: ObservableObject {
    static let shared = DisplayCoordinator()

    /// Current display layout. Only republished when it actually differs.
    @Published private(set) var topology: DisplayTopology = .empty

    /// True between `willSleep` and the end of the post-wake settle period.
    /// The notch and the corners are taken down while this is set; the dock
    /// stays as it is.
    @Published private(set) var isSuspended = false

    /// How long to wait after wake before trusting the display list. Displays
    /// reattach one at a time and report interim geometry while doing so.
    private var wakeSettleDelay: TimeInterval {
        topology.displays.count > 1 ? 2.5 : 1.5
    }

    /// Coalescing window for display changes. A single unplug emits a burst of
    /// notifications; we act once, after the burst.
    private let debounceInterval: TimeInterval = 0.6

    private var observers: [NSObjectProtocol] = []
    private var debounceTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private let log = Log.shared

    private init() {}

    // MARK: - Lifecycle

    /// Begin observing. Safe to call once; repeated calls are ignored.
    func start() {
        guard observers.isEmpty else { return }

        topology = .current()
        log.log(.info, "Initial topology — \(topology.summary)")

        let workspace = NSWorkspace.shared.notificationCenter

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        })

        observers.append(workspace.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        })

        observers.append(workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        })

        observers.append(workspace.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        })
    }

    // No deinit: this is a process-lifetime singleton, so its observers are
    // torn down by process exit. A deinit would also be nonisolated and could
    // not touch the main-actor state it would need to clean up.

    // MARK: - Event handling

    private func screenParametersChanged() {
        // While suspended the display list is still churning; the post-wake
        // settle will publish the authoritative topology.
        guard !isSuspended else { return }

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.debounceInterval))
            guard !Task.isCancelled else { return }
            self.publishTopology(reason: "display configuration changed")
        }
    }

    private func systemWillSleep() {
        log.log(.info, "System going to sleep — suspending modules")
        debounceTask?.cancel()
        // Cleared as well as cancelled: `systemDidWake` takes a task still
        // being there to mean a settle is already under way.
        wakeTask?.cancel()
        wakeTask = nil
        isSuspended = true
    }

    private func systemDidWake() {
        // Both didWake and screensDidWake can fire; collapse them into one settle.
        guard wakeTask == nil else { return }

        log.log(.info, "System woke — waiting \(wakeSettleDelay)s for displays to settle")
        wakeTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.wakeSettleDelay))
            guard !Task.isCancelled else { return }
            self.wakeTask = nil
            // Displays first: lifting the suspension is what lets modules
            // draw again, and they must draw on the layout as it is now.
            self.publishTopology(reason: "wake settled", force: true)
            self.isSuspended = false
        }
    }

    /// Recapture the display list and republish only if something changed.
    ///
    /// The equality check is what keeps windows still: a notification that does
    /// not actually alter the layout produces no downstream work at all.
    private func publishTopology(reason: String, force: Bool = false) {
        let fresh = DisplayTopology.current()
        guard force || fresh != topology else {
            log.log(.debug, "Topology unchanged after \(reason) — no work")
            return
        }
        log.log(.info, "Topology updated (\(reason)) — \(fresh.summary)")
        topology = fresh
    }
}
