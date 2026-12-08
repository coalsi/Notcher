//
//  NotchHost.swift
//  Notcher
//
//  One notch per display, holding every widget switched on for that display.
//
//  The window belongs to a per-display host, and modules are widgets laid out
//  side by side inside it — so Claude, Music and Local can share a notch, and
//  each display chooses its own set.
//
//  The manager is reconciled like everything else: it diffs the widgets each
//  display should show against what is on screen, and only creates, resizes or
//  closes a window when that actually changed.
//

import AppKit
import SwiftUI

/// The widgets a notch is showing, in order. Observed by the notch's view, so
/// adding or removing a widget updates the existing window in place.
@MainActor
final class NotchHostModel: ObservableObject {
    let display: String
    @Published var widgets: [NotchModule] = []
    /// How tall the tallest widget's content is. Every slot is this tall, so
    /// widgets can pin to its top and line up row for row.
    @Published var blockHeight: CGFloat = 0

    init(display: String) {
        self.display = display
    }
}

@MainActor
final class NotchHostManager {
    static let shared = NotchHostManager()

    static let dividerWidth: CGFloat = 1

    private final class Host {
        let model: NotchHostModel
        let controller: NotchWindowController
        var metrics: NotchMetrics
        var frame: CGRect
        var widgetIDs: [String]

        init(model: NotchHostModel, controller: NotchWindowController,
             metrics: NotchMetrics, frame: CGRect, widgetIDs: [String]) {
            self.model = model
            self.controller = controller
            self.metrics = metrics
            self.frame = frame
            self.widgetIDs = widgetIDs
        }
    }

    /// Hosts by display key.
    private var hosts: [String: Host] = [:]
    private let log = Log.shared

    private init() {}

    /// Widgets `display` should show, left to right.
    func widgets(for display: String, among modules: [NotchModule]) -> [NotchModule] {
        DisplayConfig.forDisplay(display).sorted(modules).filter { $0.isEnabled(on: display) }
    }

    // MARK: Reconcile

    func reconcile(_ modules: [NotchModule], topology: DisplayTopology, suspended: Bool) {
        guard !suspended, !topology.isEmpty else {
            dismissAll(modules)
            return
        }

        // Close notches on displays that went away. A display that is unplugged
        // simply loses its notch; nothing relocates to another screen.
        for key in hosts.keys where topology.display(key: key) == nil {
            close(key, because: "its display was disconnected")
        }

        var visible = Set<String>()

        for display in topology.displays {
            let widgets = widgets(for: display.key, among: modules)

            guard !widgets.isEmpty else {
                close(display.key, because: "no widgets are on for \(display.name)#\(display.id)")
                continue
            }

            visible.formUnion(widgets.map(\.id))

            let size = DisplayConfig.forDisplay(display.key).size
            let metrics = Self.metrics(for: widgets, size: size, display: display.key)
            let block = Self.blockHeight(for: widgets, size: size, display: display.key)
            let ids = widgets.map(\.id)

            if let host = hosts[display.key] {
                if host.widgetIDs != ids {
                    host.model.widgets = widgets
                    host.widgetIDs = ids
                    log.log(.info, "Notch on \(display.name)#\(display.id) now shows: \(widgets.map(\.name).joined(separator: ", "))")
                }
                if host.model.blockHeight != block { host.model.blockHeight = block }
                // Untouched when nothing changed — this is what keeps the notch
                // still through unrelated display events.
                if host.metrics != metrics || host.frame != display.frame {
                    host.controller.apply(metrics: metrics, on: display)
                    host.metrics = metrics
                    host.frame = display.frame
                }
            } else {
                let model = NotchHostModel(display: display.key)
                model.widgets = widgets
                model.blockHeight = block
                let key = display.key
                let controller = NotchWindowController(
                    content: AnyView(NotchHostContent(model: model)),
                    metrics: metrics,
                    onControl: { [weak self] control in self?.perform(control, on: key) }
                )
                controller.present()
                controller.apply(metrics: metrics, on: display)
                hosts[display.key] = Host(
                    model: model, controller: controller,
                    metrics: metrics, frame: display.frame, widgetIDs: ids
                )
                log.log(.info, "Notch created on \(display.name)#\(display.id): \(widgets.map(\.name).joined(separator: ", "))")
            }
        }

        // Tell widgets whether they are on screen anywhere, so they poll only
        // when seen.
        for module in modules {
            module.setVisible(visible.contains(module.id))
        }
    }

    /// Hand a clicked control to the widget that drew it. Ids are
    /// "<widget id>/<control>".
    private func perform(_ control: String, on display: String) {
        let parts = control.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2,
              let widget = ModuleRegistry.shared.notchWidgets.first(where: { $0.id == parts[0] }) else {
            log.log(.warn, "Notch control with no owner: \(control)")
            return
        }
        widget.performNotchControl(parts[1], on: display)
    }

    /// Close every notch. Used for sleep and on termination.
    func dismissAll(_ modules: [NotchModule]) {
        for key in hosts.keys { close(key, because: "all notches are closing") }
        for module in modules { module.setVisible(false) }
    }

    private func close(_ display: String, because reason: String) {
        guard let host = hosts.removeValue(forKey: display) else { return }
        host.controller.dismiss()
        log.log(.info, "Notch closed on display \(display) — \(reason)")
    }

    /// A notch holding `widgets` as `display` would draw them, as a plain view
    /// with its size. Used to render documentation images of combinations that
    /// are not currently on screen. `hovered` and `armed` put a control in
    /// that pointer state.
    func previewView(
        widgets: [NotchModule], display: String, hovered: String? = nil, armed: String? = nil
    ) -> (view: AnyView, size: CGSize) {
        let size = DisplayConfig.forDisplay(display).size
        let metrics = Self.metrics(for: widgets, size: size, display: display)
        let model = NotchHostModel(display: display)
        model.widgets = widgets
        model.blockHeight = Self.blockHeight(for: widgets, size: size, display: display)
        let interaction = NotchInteraction()
        interaction.showState(hovered: hovered, armed: armed)
        let view = NotchWindowController.chromeView(
            content: AnyView(NotchHostContent(model: model)),
            metrics: metrics,
            interaction: interaction
        )
        return (view, CGSize(width: metrics.width + metrics.earSize * 2, height: metrics.height))
    }

    /// The window controller of a display's notch, for the self-test.
    func controller(for display: String) -> NotchWindowController? {
        hosts[display]?.controller
    }

    // MARK: Geometry

    /// Content height of the tallest of `widgets`.
    static func blockHeight(for widgets: [NotchModule], size: NotchSize, display: String) -> CGFloat {
        widgets.map { $0.contentHeight(size, on: display) }.max() ?? 0
    }

    /// Geometry for a notch holding `widgets`.
    ///
    /// Counted exactly the way `NotchHostContent` lays the row out: each widget
    /// at its own content width, a divider with spacing on both sides between
    /// neighbours, and an edge inset at each end. The height fits the tallest
    /// widget, and never drops below the size's minimum.
    static func metrics(for widgets: [NotchModule], size: NotchSize, display: String) -> NotchMetrics {
        let content = widgets.reduce(CGFloat(0)) { $0 + $1.contentWidth(size, on: display) }
        let gaps = CGFloat(max(widgets.count - 1, 0)) * (size.statSpacing * 2 + dividerWidth)
        let block = blockHeight(for: widgets, size: size, display: display)
        let height = max(size.notchHeight, ceil(block + size.bottomPadding + size.verticalSlack))

        // The curves where the notch meets the screen edge and the ones at its
        // bottom use the same radius. Each side has one of each stacked on the
        // same edge, so on a notch too short for both the radius is capped at
        // half the height rather than letting the two curves collide.
        let radius = min(DisplayConfig.cornerRadius, height / 2)

        return NotchMetrics(
            width: ceil(content + gaps + size.edgeInset * 2),
            height: height,
            earSize: radius,
            bottomCornerRadius: radius
        )
    }
}

// MARK: - Views

/// The row of widgets inside a notch.
private struct NotchHostContent: View {
    @ObservedObject var model: NotchHostModel
    @ObservedObject private var config: DisplayConfig

    init(model: NotchHostModel) {
        self.model = model
        config = DisplayConfig.forDisplay(model.display)
    }

    var body: some View {
        let size = config.size

        HStack(spacing: size.statSpacing) {
            ForEach(Array(model.widgets.enumerated()), id: \.element.id) { index, widget in
                if index > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: NotchHostManager.dividerWidth, height: size.artworkSize * 0.75)
                }
                WidgetSlot(widget: widget, size: size, display: model.display, height: model.blockHeight)
            }
        }
        .padding(.horizontal, size.edgeInset)
        .padding(.bottom, size.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One widget, pinned to the width it reported and to the height of the
/// tallest widget in the notch.
///
/// The frame uses the same `contentWidth` the manager sums to size the window,
/// so a widget cannot draw wider than the room reserved for it. Every slot
/// being the same height is what lets stat columns in neighbouring widgets
/// start at the same line.
private struct WidgetSlot: View {
    @ObservedObject var widget: NotchModule
    let size: NotchSize
    let display: String
    let height: CGFloat

    var body: some View {
        widget.makeContentView(on: display)
            .frame(
                width: widget.contentWidth(size, on: display),
                height: height > 0 ? height : nil,
                alignment: widget.slotAlignment
            )
    }
}
