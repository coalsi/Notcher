//
//  DockView.swift
//  Notcher
//
//  Draws the dock. Purely visual: the window controller handles the pointer,
//  using the same `DockLayout` this view draws from.
//

import SwiftUI

struct DockView: View {
    @ObservedObject var model: DockModel

    var body: some View {
        let layout = model.layout
        let m = layout.metrics

        ZStack(alignment: .topLeading) {
            // Fills whatever size the window is, so the silhouette stretches
            // smoothly while the window animates to a new width.
            DockSilhouette(radius: m.radius)
                .fill(Color.black)

            ForEach(layout.dividers, id: \.self) { x in
                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1, height: m.dividerHeight)
                    .position(x: x, y: m.dividerTop + m.dividerHeight / 2)
            }

            ForEach(layout.slots.filter { $0.item.kind != .placeholder }) { slot in
                DockIconView(
                    icon: model.icon(for: slot.item),
                    metrics: m,
                    isRunning: model.running.contains(slot.id),
                    isFrontmost: model.frontmost == slot.id,
                    isLaunching: model.launching.contains(slot.id),
                    isHovered: model.hovered == slot.id,
                    isPressed: model.pressed == slot.id,
                    isElsewhere: model.raised.contains(slot.id) || model.landing == slot.id,
                    isDropTarget: model.dropTarget == slot.id
                )
                .position(x: slot.rect.midX, y: m.height / 2)
                .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
            }

            if !layout.info.isEmpty {
                InfoBlockView(layout: layout, stats: model.stats, nowPlaying: model.nowPlaying, pressed: model.pressedInfo)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: layout)
    }
}

private struct DockIconView: View {
    let icon: NSImage
    let metrics: DockMetrics
    let isRunning: Bool
    let isFrontmost: Bool
    let isLaunching: Bool
    let isHovered: Bool
    let isPressed: Bool
    /// Raised out of the dock, or flying back to it, in a window of its own;
    /// hide this copy.
    let isElsewhere: Bool
    /// Files dragged from another app would be dropped here.
    let isDropTarget: Bool

    private var scale: CGFloat {
        if isDropTarget { return 1.15 }
        return isHovered ? metrics.hoverScale : 1
    }

    var body: some View {
        // In Slim the icon runs past the bottom of this frame; the window's
        // edge — the bottom of the screen — cuts it off.
        ZStack(alignment: .top) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: metrics.iconSize, height: metrics.iconSize)
                .scaleEffect(scale, anchor: .bottom)
                .brightness(isPressed ? -0.3 : isDropTarget ? 0.12 : 0)
                .offset(y: metrics.iconTop)
                .opacity(isElsewhere ? 0 : 1)

            RunningIndicator(isRunning: isRunning, isFrontmost: isFrontmost, isLaunching: isLaunching)
                .offset(y: metrics.indicatorTop)
        }
        .frame(width: metrics.iconSize, height: metrics.height, alignment: .top)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isHovered)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isDropTarget)
        .animation(.easeOut(duration: 0.08), value: isPressed)
    }
}

/// A dot under a running app; a short bar under the app in front.
private struct RunningIndicator: View {
    let isRunning: Bool
    let isFrontmost: Bool
    let isLaunching: Bool

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(isFrontmost ? 0.95 : 0.55))
            .frame(width: isFrontmost ? 12 : 4, height: 4)
            .opacity(isRunning || isLaunching ? 1 : 0)
            .modifier(Pulse(active: isLaunching))
            .animation(.easeInOut(duration: 0.2), value: isFrontmost)
            .animation(.easeInOut(duration: 0.2), value: isRunning)
    }
}

/// Breathes while an app is starting up.
private struct Pulse: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.phaseAnimator([1.0, 0.25]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 0.55)
            }
        } else {
            content
        }
    }
}
