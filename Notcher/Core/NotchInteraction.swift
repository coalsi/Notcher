//
//  NotchInteraction.swift
//  Notcher
//
//  The few places in a notch that react to the pointer.
//
//  A notch is a passive overlay: it ignores the mouse, so clicks land on
//  whatever it covers, and it turns see-through while the pointer is over it.
//  Controls are the exception. A widget marks a view with `notchControl`, and
//  while the pointer is over one the notch stays solid and takes the click.
//
//  SwiftUI's own buttons are not used for this. The notch window never becomes
//  key and its app is never active, which is exactly the situation where a
//  hosted button's first click is spent activating the window. Instead the
//  window hands every mouse-down here, and this type decides what it hit —
//  one code path, with nothing depending on focus.
//

import SwiftUI

/// One control's place in a notch.
struct NotchControlFrame: Equatable, Sendable {
    enum Kind: Sendable {
        /// Keeps the notch solid under the pointer; clicking does nothing.
        case area
        /// Acts on a click.
        case button
        /// Acts on a second click within a few seconds of the first.
        case confirmButton
    }

    /// Unique in the notch: "<widget id>/<control>", e.g. "memory/stop:4821".
    let id: String
    let kind: Kind
    /// In the notch window's coordinates, origin at the top left.
    let rect: CGRect
}

struct NotchControlsKey: PreferenceKey {
    static let defaultValue: [NotchControlFrame] = []

    static func reduce(value: inout [NotchControlFrame], nextValue: () -> [NotchControlFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// Pointer state for one notch. Widgets read it from the environment to draw
/// a control as hovered or armed.
@MainActor
final class NotchInteraction: ObservableObject {
    /// The coordinate space control frames are reported in.
    static let space = "notch"

    /// How long a confirm button stays armed after its first click.
    private static let armedFor: Duration = .seconds(4)

    /// The control under the pointer.
    @Published private(set) var hovered: String?
    /// The confirm button waiting for its second click.
    @Published private(set) var armed: String?

    private(set) var controls: [NotchControlFrame] = []

    /// Told when the controls move, appear or go, so the window can update
    /// what it tracks.
    var onControlsChange: (() -> Void)?
    /// Carries out a control's action.
    var perform: ((String) -> Void)?

    private var disarm: Task<Void, Never>?

    func setControls(_ new: [NotchControlFrame]) {
        guard new != controls else { return }
        controls = new
        // A control can vanish while armed or hovered — its job ended.
        if let armed, !new.contains(where: { $0.id == armed }) { cancelArmed() }
        if let hovered, !new.contains(where: { $0.id == hovered }) { self.hovered = nil }
        onControlsChange?()
    }

    func setHovered(_ id: String?) {
        guard hovered != id else { return }
        hovered = id
    }

    /// The control at `point`, in the window's top-left coordinates. A button
    /// wins over the area it sits in.
    func control(at point: CGPoint) -> NotchControlFrame? {
        controls.first { $0.kind != .area && $0.rect.contains(point) }
            ?? controls.first { $0.kind == .area && $0.rect.contains(point) }
    }

    /// A mouse-down at `point`, in the window's top-left coordinates.
    func click(at point: CGPoint) {
        guard let control = control(at: point) else { return }

        switch control.kind {
        case .area:
            break

        case .button:
            cancelArmed()
            perform?(control.id)

        case .confirmButton:
            if armed == control.id {
                cancelArmed()
                perform?(control.id)
            } else {
                armed = control.id
                disarm?.cancel()
                disarm = Task { [weak self] in
                    try? await Task.sleep(for: Self.armedFor)
                    guard !Task.isCancelled else { return }
                    self?.armed = nil
                }
            }
        }
    }

    /// Put the notch in a given pointer state without a pointer, for
    /// rendering documentation images.
    func showState(hovered: String?, armed: String?) {
        disarm?.cancel()
        self.hovered = hovered
        self.armed = armed
    }

    private func cancelArmed() {
        disarm?.cancel()
        disarm = nil
        if armed != nil { armed = nil }
    }
}

extension View {
    /// Mark this view as a control in its notch. `id` is
    /// "<widget id>/<control>"; the widget receives the part after the slash
    /// in `performNotchControl` when the control is clicked.
    func notchControl(_ id: String, kind: NotchControlFrame.Kind = .button) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: NotchControlsKey.self,
                    value: [NotchControlFrame(id: id, kind: kind, rect: proxy.frame(in: .named(NotchInteraction.space)))]
                )
            }
        )
    }
}
