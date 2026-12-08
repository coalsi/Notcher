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
        log.log(.info, "Registered \(module.name) on \(module.enabledDisplays.count) display(s)")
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

        reconcileAll(
            topology: coordinator.topology,
            suspended: coordinator.isSuspended,
            reason: "startup"
        )
    }

    /// The modules that are widgets in a notch.
    var notchWidgets: [NotchModule] { modules.compactMap { $0 as? NotchModule } }

    // MARK: - Reconciliation

    func moduleDidChange(_ module: Module) {
        requestReconcile(reason: "\(module.name) changed")
    }

    /// Coalesce reconcile requests so a burst of settings changes produces one pass.
    func requestReconcile(reason: String) {
        pendingReconcile?.cancel()
        pendingReconcile = Task { [weak self] in
            // Yield so a batch of synchronous property writes settles first.
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.pendingReconcile = nil
            self.reconcileAll(
                topology: self.coordinator.topology,
                suspended: self.coordinator.isSuspended,
                reason: reason
            )
        }
    }

    private func reconcileAll(topology: DisplayTopology, suspended: Bool, reason: String) {
        log.log(.debug, "Reconciling \(modules.count) modules (\(reason))")
        // Most modules own their windows. Notch widgets do not: the host
        // manager lays out whichever of them share each display.
        for module in modules where !(module is NotchModule) {
            module.reconcile(topology, suspended: suspended)
        }
        NotchHostManager.shared.reconcile(notchWidgets, topology: topology, suspended: suspended)
        // No objectWillChange here. Each module publishes its own state and the
        // menu observes modules directly; emitting from inside a reconcile that
        // may itself run during a view update triggers SwiftUI's "publishing
        // changes from within view updates" warning.
    }

    // MARK: - User actions

    /// Switch a module on or off for one display. Widgets enabled on the same
    /// display share its notch, so turning one on never turns another off.
    func toggle(_ module: Module, on display: String) {
        module.setEnabled(!module.isEnabled(on: display), on: display)
    }

    /// Close every window. Called on termination.
    func teardownAll() {
        for module in modules { module.teardown() }
        NotchHostManager.shared.dismissAll(notchWidgets)
    }
}
