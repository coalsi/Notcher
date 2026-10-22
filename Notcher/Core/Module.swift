//
//  Module.swift
//  Notcher
//
//  Base classes for Notcher modules.
//
//  Modules expose a single entry point, `reconcile(_:suspended:)`, which brings
//  actual state in line with desired state. It is idempotent: calling it when
//  nothing has changed does nothing. Every trigger — display change, wake,
//  settings edit, enable/disable — routes through it, so there is exactly one
//  code path that can move a window.
//

import SwiftUI
import AppKit

/// A module's one-line status, plus how prominently to render it.
struct ModuleStatus {
    enum Tone {
        /// Normal running state.
        case normal
        /// Switched off — de-emphasised.
        case muted
        /// Needs attention, e.g. the assigned display is unplugged.
        case warning
    }

    let text: String
    let tone: Tone

    init(_ text: String, tone: Tone = .normal) {
        self.text = text
        self.tone = tone
    }

    static let off = ModuleStatus("Off", tone: .muted)
}

/// Determines placement rules.
enum ModuleCategory: String {
    /// Occupies the notch position on one display. At most one per display.
    case notch
    /// Draws alongside anything else, potentially on several displays.
    case effect
}

/// Base class for every module.
@MainActor
class Module: ObservableObject, Identifiable {
    let id: String
    let name: String
    let icon: String
    let category: ModuleCategory

    /// Whether the user has switched this module on. Persisted automatically.
    @Published private(set) var isEnabled: Bool = false

    init(id: String, name: String, icon: String, category: ModuleCategory) {
        self.id = id
        self.name = name
        self.icon = icon
        self.category = category
        if UserDefaults.standard.object(forKey: Self.enabledKey(for: id)) != nil {
            _isEnabled = Published(
                initialValue: UserDefaults.standard.bool(forKey: Self.enabledKey(for: id))
            )
        }
    }

    static func enabledKey(for id: String) -> String { "notcher.module.\(id).enabled" }

    /// Change the enabled flag and persist it.
    ///
    /// `notify: false` is used by the registry when it is already inside a
    /// reconcile pass, so resolving a display conflict cannot recurse.
    func setEnabled(_ value: Bool, notify: Bool = true) {
        guard isEnabled != value else { return }
        isEnabled = value
        UserDefaults.standard.set(value, forKey: Self.enabledKey(for: id))
        if notify { setNeedsReconcile() }
    }

    // MARK: Overridable

    /// Bring windows in line with the desired state. Must be idempotent.
    func reconcile(_ topology: DisplayTopology, suspended: Bool) {}

    /// Release every window and observer unconditionally.
    func teardown() {}

    /// The module's settings page, shown in the menu.
    ///
    /// There is deliberately only one settings UI. An earlier version had a
    /// compact one in the menu and a fuller one in a separate window; keeping
    /// two hand-written UIs for the same values meant they drifted apart.
    var detailView: AnyView { AnyView(EmptyView()) }

    /// One-line summary shown under the module's name in the menu, so the
    /// common questions — is it on, which screen is it on — are answered
    /// without opening anything.
    var status: ModuleStatus { isEnabled ? ModuleStatus("On") : .off }

    /// Notify the registry that something changed which may affect windows.
    func setNeedsReconcile() {
        ModuleRegistry.shared.moduleDidChange(self)
    }
}

// MARK: - Notch modules

/// Geometry of a notch window. `Equatable` so `reconcile` can tell a real
/// change from a no-op and leave the window untouched in the latter case.
struct NotchMetrics: Equatable {
    var width: CGFloat
    var height: CGFloat
    var earSize: CGFloat
    var bottomCornerRadius: CGFloat
}

/// Base class for modules that draw a notch hanging from the top of a display.
///
/// Owns exactly one window and guarantees it is closed before the reference is
/// dropped. The previous version replaced the controller reference on every wake
/// without closing the old window, leaking an `NSWindow` per sleep cycle.
@MainActor
class NotchModule: Module {
    /// The display the user assigned this module to.
    @Published var assignedDisplayID: CGDirectDisplayID {
        didSet {
            guard oldValue != assignedDisplayID else { return }
            UserDefaults.standard.set(Int(assignedDisplayID), forKey: displayIDKey)
            setNeedsReconcile()
        }
    }

    private var window: NotchWindowController?
    private var placedDisplayID: CGDirectDisplayID?
    private var placedMetrics: NotchMetrics?
    private var placedFrame: CGRect?

    /// Whether this module has successfully shown a window since launch.
    /// Gates the one-time startup fallback below.
    private var hasPlacedSinceLaunch = false

    let displayIDKey: String

    init(id: String, name: String, icon: String, displayIDKey: String) {
        self.displayIDKey = displayIDKey
        if let saved = UserDefaults.standard.object(forKey: displayIDKey) as? Int {
            _assignedDisplayID = Published(initialValue: CGDirectDisplayID(saved))
        } else {
            _assignedDisplayID = Published(initialValue: CGMainDisplayID())
        }
        super.init(id: id, name: name, icon: icon, category: .notch)
    }

    // MARK: Subclass hooks

    /// Current geometry, derived from the module's settings.
    func currentMetrics() -> NotchMetrics {
        NotchMetrics(width: 220, height: 40, earSize: 12, bottomCornerRadius: 16)
    }

    /// Build the SwiftUI content. Called once per window, not on every update —
    /// rebuilding the hosting controller on each change is itself a flicker source.
    func makeContentView() -> AnyView { AnyView(EmptyView()) }

    /// Called when the module becomes visible (window created).
    func moduleDidBecomeVisible() {}

    /// Called when the module's window goes away.
    func moduleDidBecomeHidden() {}

    // MARK: Reconcile

    override func reconcile(_ topology: DisplayTopology, suspended: Bool) {
        guard isEnabled, !suspended, !topology.isEmpty else {
            closeWindow()
            return
        }

        // macOS reassigns CGDirectDisplayIDs between sessions, so a stored ID
        // can be stale on first launch (or after migrating from another app).
        // Adopt the primary display once, at startup only, so the module is
        // never invisible for a reason the user cannot see.
        //
        // After the module has appeared once, a missing display means the
        // monitor was genuinely unplugged — hide rather than relocating, so an
        // unplug does not make the notch reappear on a screen the user never
        // chose. That relocation was a long-standing annoyance in the old app.
        if !topology.contains(assignedDisplayID) {
            guard !hasPlacedSinceLaunch, let fallback = topology.primary else {
                closeWindow()
                return
            }
            Log.shared.log(
                .warn,
                "\(name): saved display \(assignedDisplayID) not present — using \(fallback.name)#\(fallback.id)"
            )
            assignedDisplayID = fallback.id
        }

        guard let target = topology.display(id: assignedDisplayID) else {
            closeWindow()
            return
        }

        let metrics = currentMetrics()

        // Already correct — nothing to do. This early return is what keeps the
        // notch perfectly still through unrelated display events.
        if window != nil,
           placedDisplayID == assignedDisplayID,
           placedMetrics == metrics,
           placedFrame == target.frame {
            return
        }

        if window == nil {
            let controller = NotchWindowController(content: makeContentView(), metrics: metrics)
            window = controller
            controller.present()
            moduleDidBecomeVisible()
            Log.shared.log(.info, "\(name): window created on \(target.name)#\(target.id)")
        } else if placedDisplayID != assignedDisplayID {
            Log.shared.log(.info, "\(name): moved to \(target.name)#\(target.id)")
        }

        // Resize and reposition in place. No teardown, no rebuild.
        window?.apply(metrics: metrics, on: target)

        placedDisplayID = assignedDisplayID
        placedMetrics = metrics
        placedFrame = target.frame
        hasPlacedSinceLaunch = true
    }

    override func teardown() {
        closeWindow()
    }

    private func closeWindow() {
        guard window != nil else { return }
        window?.dismiss()
        window = nil
        placedDisplayID = nil
        placedMetrics = nil
        placedFrame = nil
        moduleDidBecomeHidden()
        Log.shared.log(.info, "\(name): window closed")
    }

    /// Name of the assigned display, or nil when it is not currently attached.
    var assignedDisplayName: String? {
        DisplayCoordinator.shared.topology.display(id: assignedDisplayID)?.name
    }

    /// Shared status text for notch modules: off, disconnected, or
    /// "<display> · <detail>". `detail` is the module-specific part.
    func notchStatus(detail: String?) -> ModuleStatus {
        guard isEnabled else { return .off }
        guard let name = assignedDisplayName else {
            return ModuleStatus("Display disconnected", tone: .warning)
        }
        guard let detail, !detail.isEmpty else { return ModuleStatus(name) }
        return ModuleStatus("\(name) · \(detail)")
    }

    /// Displays offered in the module's picker, plus the assigned one if absent
    /// (so a disconnected monitor stays selected rather than silently changing).
    func selectableDisplays(_ topology: DisplayTopology) -> [DisplaySnapshot] {
        var list = topology.displays
        if !topology.contains(assignedDisplayID) {
            list.append(DisplaySnapshot(
                id: assignedDisplayID,
                name: "Disconnected display",
                frame: .zero,
                visibleFrame: .zero
            ))
        }
        return list
    }
}
