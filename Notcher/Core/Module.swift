//
//  Module.swift
//  Notcher
//
//  Base classes for Notcher modules.
//
//  Everything is switched on per display: a module holds the set of displays
//  it is enabled on, and its settings are stored per display too. The menu
//  opened on a monitor reads and writes that monitor's entries only.
//
//  Modules expose a single entry point, `reconcile(_:suspended:)`, which brings
//  actual state in line with desired state. It is idempotent: calling it when
//  nothing has changed does nothing. Every trigger — display change, wake,
//  settings edit, enable/disable — routes through it, so there is exactly one
//  code path that can move a window.
//
//  Notch modules are the exception in one respect: they do not own a window.
//  They are widgets, and `NotchHostManager` lays the widgets enabled on a
//  display side by side in that display's single notch. A widget can put
//  controls in the notch (`notchControl`); clicks on them come back through
//  `performNotchControl`.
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
        /// Needs attention.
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

/// Base class for every module.
///
/// A plain `Module` owns whatever windows it draws. A `NotchModule` is a
/// widget in a display's notch and owns none.
@MainActor
class Module: ObservableObject, Identifiable {
    let id: String
    let name: String
    let icon: String

    /// Keys of the displays this module is switched on for. Persisted.
    @Published private(set) var enabledDisplays: Set<String>

    init(id: String, name: String, icon: String) {
        self.id = id
        self.name = name
        self.icon = icon
        enabledDisplays = Set(UserDefaults.standard.stringArray(forKey: Self.displaysKey(for: id)) ?? [])
    }

    /// Where a module's set of enabled displays is stored.
    nonisolated static func displaysKey(for id: String) -> String { "notcher.module.\(id).displays" }

    /// True when the module is on for at least one display.
    var isEnabled: Bool { !enabledDisplays.isEmpty }

    func isEnabled(on display: String) -> Bool { enabledDisplays.contains(display) }

    /// Switch the module on or off for one display, and persist it.
    func setEnabled(_ value: Bool, on display: String) {
        guard isEnabled(on: display) != value else { return }
        if value {
            enabledDisplays.insert(display)
        } else {
            enabledDisplays.remove(display)
        }
        UserDefaults.standard.set(enabledDisplays.sorted(), forKey: Self.displaysKey(for: id))
        setNeedsReconcile()
    }

    // MARK: Overridable

    /// Bring windows in line with the desired state. Must be idempotent.
    func reconcile(_ topology: DisplayTopology, suspended: Bool) {}

    /// Release every window and observer unconditionally.
    func teardown() {}

    /// The module's settings page for one display, shown in the menu.
    ///
    /// This is deliberately the only settings UI a module has: two
    /// hand-written ones for the same values drift apart.
    func detailView(for display: String) -> AnyView { AnyView(EmptyView()) }

    /// One-line summary for one display, shown under the module's name in the
    /// menu, so "is it on, what is it showing" is answered without opening it.
    func status(for display: String) -> ModuleStatus {
        isEnabled(on: display) ? ModuleStatus("On") : .off
    }

    /// Notify the registry that something changed which may affect windows.
    func setNeedsReconcile() {
        ModuleRegistry.shared.moduleDidChange(self)
    }
}

// MARK: - Notch modules

/// Geometry of a notch window. `Equatable` so a reconcile pass can tell a real
/// change from a no-op and leave the window untouched in the latter case.
struct NotchMetrics: Equatable {
    var width: CGFloat
    var height: CGFloat
    var earSize: CGFloat
    var bottomCornerRadius: CGFloat
}

/// Base class for widgets shown in a notch.
///
/// A widget says how much room it needs on a display at a given notch size, and
/// what to draw there. It never touches a window: the `NotchHostManager` owns
/// one window per display and lays out the widgets enabled on it. The same
/// widget can be on several displays at once, each with its own settings.
@MainActor
class NotchModule: Module {
    /// Whether the widget is on screen on any display right now.
    private(set) var isVisible = false

    // MARK: Subclass hooks

    /// Width the widget's content needs on `display` at `size`, excluding the
    /// notch's own edge insets and dividers. The host frames the widget to
    /// exactly this width and sizes the window from the same number, so the
    /// two cannot disagree.
    func contentWidth(_ size: NotchSize, on display: String) -> CGFloat { size.columnWidth }

    /// Height of the widget's content. The notch fits the tallest widget on
    /// the display and adds its own padding.
    func contentHeight(_ size: NotchSize, on display: String) -> CGFloat {
        size.statBlockHeight(bar: false, footer: false)
    }

    /// Where the widget sits in its slot when a neighbour is taller. Widgets
    /// built from stat columns pin to the top so their rows line up with the
    /// neighbour's; anything else centres.
    var slotAlignment: Alignment { .leading }

    /// A control inside the widget was clicked: `control` is the part of the
    /// `notchControl` id after "<widget id>/".
    func performNotchControl(_ control: String, on display: String) {}

    /// The widget's SwiftUI content for one display's notch.
    func makeContentView(on display: String) -> AnyView { AnyView(EmptyView()) }

    /// Called when the widget first appears in any notch — start polling here.
    func moduleDidBecomeVisible() {}

    /// Called when the widget has left every notch — stop polling here.
    func moduleDidBecomeHidden() {}

    // MARK: Driven by NotchHostManager

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            moduleDidBecomeVisible()
        } else {
            moduleDidBecomeHidden()
        }
    }

    /// Shared status text for notch widgets: "Off", or the widget's own detail.
    func notchStatus(on display: String, detail: String?) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        guard let detail, !detail.isEmpty else { return ModuleStatus("On") }
        return ModuleStatus(detail)
    }
}
