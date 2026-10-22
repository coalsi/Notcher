//
//  NotcherMenuView.swift
//  Notcher
//
//  The menu bar popover.
//
//  The whole view is pinned to one fixed size and pages slide horizontally
//  within it. Nothing here can change the popover's dimensions, which is what
//  removes the jumping: the previous menu expanded rows inline, so NSPopover
//  animated its own resize while SwiftUI animated the disclosure, and the two
//  animations fought over the same frames.
//

import SwiftUI

struct NotcherMenuView: View {
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject private var navigation = MenuNavigation.shared

    var body: some View {
        ZStack {
            switch navigation.page {
            case .root:
                MenuRootPage(registry: registry)
                    .transition(.move(edge: .leading).combined(with: .opacity))

            case .module(let id):
                if let module = registry.modules.first(where: { $0.id == id }) {
                    ModuleDetailPage(module: module)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    // The module list is fixed at launch, so this is unreachable
                    // in practice; falling back beats showing a blank popover.
                    MenuRootPage(registry: registry)
                }

            case .app:
                AppSettingsPage()
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(width: MenuMetrics.width, height: MenuMetrics.height)
        // Pages slide in from off-screen; without clipping they would be drawn
        // outside the popover during the transition.
        .clipped()
    }
}

// MARK: - Root page

private struct MenuRootPage: View {
    @ObservedObject var registry: ModuleRegistry

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Notcher")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    MenuNavigation.shared.push(.app)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("App settings")
            }
            .padding(.horizontal, MenuMetrics.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(registry.modules) { module in
                        ModuleListRow(module: module, registry: registry)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()

            HStack {
                Text("Notcher \(Bundle.appVersion)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, MenuMetrics.horizontalPadding)
            .padding(.vertical, 8)
        }
        .frame(width: MenuMetrics.width, height: MenuMetrics.height)
    }
}

/// One module in the list: icon, name, live status, a switch, and a chevron
/// into its settings.
///
/// The switch and the row are separate hit targets — clicking the row opens
/// settings, clicking the switch toggles. In the old menu the switch and the
/// disclosure arrow sat side by side at mini size and were easy to mis-hit.
private struct ModuleListRow: View {
    @ObservedObject var module: Module
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject private var coordinator = DisplayCoordinator.shared

    @State private var isHovered = false

    private var status: ModuleStatus { module.status }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                MenuNavigation.shared.push(.module(module.id))
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: module.icon)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(module.isEnabled ? Color.accentColor : Color.secondary)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(module.name)
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)

                        Text(status.text)
                            .font(.system(size: 10.5))
                            .foregroundStyle(status.tone.style)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(
                get: { module.isEnabled },
                set: { _ in registry.toggle(module) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .help(module.isEnabled ? "Turn off \(module.name)" : "Turn on \(module.name)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.06) : .clear)
        )
        .onHover { isHovered = $0 }
    }
}

private extension ModuleStatus.Tone {
    var style: HierarchicalShapeStyle {
        switch self {
        case .normal:  return .secondary
        case .muted:   return .tertiary
        case .warning: return .secondary
        }
    }
}

// MARK: - Module detail

private struct ModuleDetailPage: View {
    @ObservedObject var module: Module

    var body: some View {
        MenuPageLayout(title: module.name, onBack: { MenuNavigation.shared.popToRoot() }) {
            // Every page leads with the on/off switch, so the most important
            // control is always in the same place.
            MenuSection("Status") {
                Toggle(isOn: Binding(
                    get: { module.isEnabled },
                    set: { _ in ModuleRegistry.shared.toggle(module) }
                )) {
                    Text(module.isEnabled ? "On" : "Off").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if case .warning = module.status.tone {
                    Label(module.status.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }

            module.detailView
        }
    }
}

// MARK: - App settings

private struct AppSettingsPage: View {
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var needsApproval = LaunchAtLogin.requiresUserApproval
    @State private var hidePointer = CursorConcealer.shared.isEnabled

    var body: some View {
        MenuPageLayout(title: "Notcher", onBack: { MenuNavigation.shared.popToRoot() }) {
            MenuSection("General") {
                Toggle(isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        // Only reflect the change if macOS accepted it.
                        if LaunchAtLogin.set(newValue) {
                            launchAtLogin = newValue
                        }
                        needsApproval = LaunchAtLogin.requiresUserApproval
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }
                )) {
                    Text("Open at login").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if needsApproval {
                    MenuFootnote("Login items for Notcher are turned off in System Settings › General › Login Items. Enable it there to allow this.")
                }

                Toggle(isOn: Binding(
                    get: { hidePointer },
                    set: { newValue in
                        hidePointer = newValue
                        CursorConcealer.shared.setEnabled(newValue)
                    }
                )) {
                    Text("Hide pointer behind overlays").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                MenuFootnote("The pointer disappears under the notch and the rounded screen corners, the way a real notch occludes it.")
            }

            MenuSection("Diagnostics") {
                MenuActionRow(label: "Reveal log file", icon: "doc.text.magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
                }
                MenuFootnote("Records display changes, sleep/wake, and network errors.")
            }

            MenuSection("About") {
                MenuFootnote("Notcher \(Bundle.appVersion)\nA menu bar app for notch displays and screen corners.")
            }
        }
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            needsApproval = LaunchAtLogin.requiresUserApproval
        }
    }
}

// MARK: - Helpers

extension Bundle {
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}
