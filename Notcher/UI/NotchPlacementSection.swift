//
//  NotchPlacementSection.swift
//  Notcher
//
//  Where a widget sits among the others in one display's notch.
//

import SwiftUI

struct NotchPlacementSection: View {
    @ObservedObject var module: NotchModule
    let display: String
    @ObservedObject private var config: DisplayConfig
    @ObservedObject private var registry = ModuleRegistry.shared

    init(module: NotchModule, display: String) {
        self.module = module
        self.display = display
        config = DisplayConfig.forDisplay(display)
    }

    var body: some View {
        // Widgets sharing this display's notch, left to right.
        let shared = NotchHostManager.shared.widgets(for: display, among: registry.notchWidgets)

        if module.isEnabled(on: display), shared.count > 1,
           let index = shared.firstIndex(where: { $0.id == module.id }) {
            MenuSection("Position in the notch") {
                MenuRow("Order") {
                    HStack(spacing: 6) {
                        moveButton("chevron.left", enabled: index > 0, offset: -1, shared: shared)
                        Text("\(index + 1) of \(shared.count)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        moveButton("chevron.right", enabled: index < shared.count - 1, offset: 1, shared: shared)
                    }
                }

                MenuFootnote("Sits beside " + ListFormatter.localizedString(
                    byJoining: shared.filter { $0.id != module.id }.map(\.name)
                ) + " on this display.")
            }
        }
    }

    private func moveButton(_ icon: String, enabled: Bool, offset: Int, shared: [NotchModule]) -> some View {
        Button {
            config.move(module, by: offset, among: shared, all: registry.notchWidgets)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(offset < 0 ? "Move left" : "Move right")
    }
}
