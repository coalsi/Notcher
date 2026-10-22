//
//  ModuleRegistry.swift
//  Notcher
//
//  Owns every module and is the sole fan-out point for reconciliation.
//
//  Modules never subscribe to system notifications themselves. The registry
//  subscribes once to `DisplayCoordinator` and reconciles every module in a
//  defined order. Any other trigger (a settings edit, a toggle) funnels through
//  `moduleDidChange` into the same pass, so there is one code path and no way
//  for two triggers to race.
//

import AppKit
import Combine

@MainActor
final class ModuleRegistry: ObservableObject {
    static let shared = ModuleRegistry()

    @Published private(set) var modules: [Module] = []

    private let coordinator = DisplayCoordinator.shared
    private var cancellables = Set<AnyCancellable>()
    private var pendingReconcile: Task<Void, Never>?
    private let log = Log.shared

    private init() {}

    // MARK: - Registration

    func register(_ module: Module) {
        modules.append(module)
        log.log(.info, "Registered \(module.name) [\(module.category.rawValue)] enabled=\(module.isEnabled)")
    }

    /// Subscribe to the coordinator and run the first reconcile pass.
    /// Call once, after all modules are registered.
    func start() {
        coordinator.$topology
            .combineLatest(coordinator.$isSuspended)
            .receive(on: RunLoop.main)
            .sink { [weak self] topology, suspended in
                self?.reconcileAll(topology: topology, suspended: suspended, reason: "coordinator")
            }
            .store(in: &cancellables)

        resolveDisplayConflicts(coordinator.topology)
        reconcileAll(
            topology: coordinator.topology,
            suspended: coordinator.isSuspended,
            reason: "startup"
        )
    }

    var notchModules: [Module] { modules.filter { $0.category == .notch } }
    var effectModules: [Module] { modules.filter { $0.category == .effect } }

    // MARK: - Reconciliation

    /// Coalesce reconcile requests so a burst of settings changes produces one pass.
    func moduleDidChange(_ module: Module) {
        pendingReconcile?.cancel()
        pendingReconcile = Task { [weak self] in
            // Yield so a batch of synchronous property writes settles first.
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.pendingReconcile = nil
            self.resolveDisplayConflicts(self.coordinator.topology)
            self.reconcileAll(
                topology: self.coordinator.topology,
                suspended: self.coordinator.isSuspended,
                reason: "\(module.name) changed"
            )
        }
    }

    private func reconcileAll(topology: DisplayTopology, suspended: Bool, reason: String) {
        log.log(.debug, "Reconciling \(modules.count) modules (\(reason))")
        for module in modules {
            module.reconcile(topology, suspended: suspended)
        }
        // No objectWillChange here. Each module publishes its own state and the
        // menu observes modules directly; emitting from inside a reconcile that
        // may itself run during a view update triggers SwiftUI's "publishing
        // changes from within view updates" warning.
    }

    /// Enforce "at most one notch module per display".
    ///
    /// Runs before reconcile so the losing module is already disabled by the
    /// time windows are placed — two notches never briefly overlap.
    private func resolveDisplayConflicts(_ topology: DisplayTopology) {
        var claimed: [CGDirectDisplayID: Module] = [:]

        for module in notchModules where module.isEnabled {
            guard let notch = module as? NotchModule else { continue }
            let displayID = notch.assignedDisplayID

            if let existing = claimed[displayID] {
                log.log(.warn, "\(notch.name) disabled — \(existing.name) already occupies display \(displayID)")
                notch.setEnabled(false, notify: false)
            } else {
                claimed[displayID] = notch
            }
        }
        _ = topology
    }

    // MARK: - User actions

    /// Toggle a module, moving conflicting notch modules out of the way.
    func toggle(_ module: Module) {
        if module.isEnabled {
            module.setEnabled(false)
            return
        }

        // Turning on a notch module evicts whatever holds that display.
        if let notch = module as? NotchModule {
            for other in notchModules where other !== notch && other.isEnabled {
                guard let otherNotch = other as? NotchModule,
                      otherNotch.assignedDisplayID == notch.assignedDisplayID else { continue }
                log.log(.info, "Turning off \(other.name) to make room for \(notch.name)")
                otherNotch.setEnabled(false, notify: false)
            }
        }

        module.setEnabled(true)
    }

    func isActive(_ module: Module) -> Bool { module.isEnabled }

    /// Close every window. Called on termination.
    func teardownAll() {
        for module in modules { module.teardown() }
    }
}
