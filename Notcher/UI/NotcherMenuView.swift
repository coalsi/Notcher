//
//  NotcherMenuView.swift
//  Notcher
//
//  The menu bar popover.
//
//  The menu is about one display: the one whose menu bar it was opened from.
//  Every switch and setting in it reads and writes that display's entries, so
//  each monitor is set up by opening the menu on that monitor.
//
//  The whole view is pinned to one fixed size and pages slide horizontally
//  within it. Nothing here can change the popover's dimensions. Rows that
//  expanded inline would have NSPopover animating its own resize while SwiftUI
//  animated the disclosure, the two fighting over the same frames.
//

import SwiftUI

struct NotcherMenuView: View {
    @ObservedObject var registry: ModuleRegistry
    @ObservedObject private var navigation = MenuNavigation.shared

    var body: some View {
        ZStack {
            switch navigation.page {
            case .root:
                MenuRootPage(registry: registry, display: navigation.display)
                    .transition(.move(edge: .leading).combined(with: .opacity))

            case .module(let id):
                if let module = registry.modules.first(where: { $0.id == id }) {
                    ModuleDetailPage(module: module, display: navigation.display)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    // The module list is fixed at launch, so this is unreachable
                    // in practice; falling back beats showing a blank popover.
                    MenuRootPage(registry: registry, display: navigation.display)
                }

            case .app:
                AppSettingsPage(display: navigation.display)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(width: MenuMetrics.width, height: MenuMetrics.height)
        // Pages slide in from off-screen; without clipping they would be drawn
        // outside the popover during the transition.
        .clipped()
        // A different display means different switches; rebuild rather than
        // carry one display's view state over to another.
        .id(navigation.display)
    }
}

/// The name to show for a display key.
@MainActor
private func displayName(for key: String) -> String {
    let name = DisplayCoordinator.shared.topology.display(key: key)?.name ?? ""
    return name.isEmpty ? "This display" : name
}

// MARK: - Root page

private struct MenuRootPage: View {
    @ObservedObject var registry: ModuleRegistry
    let display: String
    @ObservedObject private var coordinator = DisplayCoordinator.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notcher")
                        .font(.system(size: 13, weight: .semibold))
                    // Says which monitor these switches belong to.
                    Label(displayName(for: display), systemImage: "display")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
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
                .help("Settings")
            }
            .padding(.horizontal, MenuMetrics.horizontalPadding)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(registry.modules) { module in
                        ModuleListRow(module: module, registry: registry, display: display)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)

            Divider()

            HStack {
                Text(coordinator.topology.displays.count > 1
                     ? "Open the menu on another display to set that one up."
                     : "Notcher \(Bundle.appVersion)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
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
/// into its settings — all for the display the menu was opened on.
///
/// The switch and the row are separate hit targets — clicking the row opens
/// settings, clicking the switch toggles.
private struct ModuleListRow: View {
    @ObservedObject var module: Module
    @ObservedObject var registry: ModuleRegistry
    let display: String

    @State private var isHovered = false

    var body: some View {
        let status = module.status(for: display)
        let isOn = module.isEnabled(on: display)

        HStack(spacing: 10) {
            Button {
                MenuNavigation.shared.push(.module(module.id))
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: module.icon)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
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
                get: { isOn },
                set: { _ in registry.toggle(module, on: display) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .help(isOn ? "Turn off \(module.name) on this display" : "Turn on \(module.name) on this display")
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
    var style: AnyShapeStyle {
        switch self {
        case .normal:  return AnyShapeStyle(.secondary)
        case .muted:   return AnyShapeStyle(.tertiary)
        case .warning: return AnyShapeStyle(.orange)
        }
    }
}

// MARK: - Module detail

private struct ModuleDetailPage: View {
    @ObservedObject var module: Module
    let display: String

    var body: some View {
        let status = module.status(for: display)

        MenuPageLayout(title: module.name, onBack: { MenuNavigation.shared.popToRoot() }) {
            // Every page leads with the on/off switch, so the most important
            // control is always in the same place.
            MenuSection(displayName(for: display)) {
                Toggle(isOn: Binding(
                    get: { module.isEnabled(on: display) },
                    set: { _ in ModuleRegistry.shared.toggle(module, on: display) }
                )) {
                    Text(module.isEnabled(on: display) ? "On for this display" : "Off for this display")
                        .font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                if case .warning = status.tone {
                    Label(status.text, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }

            module.detailView(for: display)
        }
    }
}

// MARK: - Settings

private struct AppSettingsPage: View {
    let display: String
    @ObservedObject private var config: DisplayConfig
    @ObservedObject private var pointer = CursorConcealer.shared
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var needsApproval = LaunchAtLogin.requiresUserApproval

    init(display: String) {
        self.display = display
        config = DisplayConfig.forDisplay(display)
    }

    var body: some View {
        MenuPageLayout(title: "Settings", onBack: { MenuNavigation.shared.popToRoot() }) {
            MenuSection(displayName(for: display)) {
                MenuRow("Notch size") {
                    Picker("", selection: $config.size) {
                        ForEach(NotchSize.allCases, id: \.self) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                }
                MenuFootnote("Applies to this display’s notch. Every widget in it shares the size.")

                Toggle(isOn: $config.showTitles) {
                    Text("Widget titles").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                MenuFootnote("“Claude” and “Local”, sideways at the left of each widget.")
            }

            MenuSection("Pointer") {
                MenuRow("Over a notch") {
                    Picker("", selection: $pointer.notchHover) {
                        ForEach(NotchHoverBehavior.allCases, id: \.self) {
                            Text($0.displayName).tag($0)
                        }
                    }
                    .pickerStyle(.menu)
                }
                MenuFootnote("See through fades the notch while the pointer is on it, so you can read what it covers.")

                Toggle(isOn: $pointer.hidesBehindCorners) {
                    Text("Hide behind rounded corners").font(.system(size: 12))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            MenuSection("General") {
                Toggle(isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        LaunchAtLogin.set(newValue)
                        // Show what macOS settled on, which may not be what
                        // was asked for.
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
            }

            MenuSection("Diagnostics") {
                MenuActionRow(label: "Reveal log file", icon: "doc.text.magnifyingglass") {
                    NSWorkspace.shared.activateFileViewerSelecting([Log.fileURL])
                }
                MenuFootnote("Records display changes, sleep/wake, and network errors.")
            }

            MenuSection("About") {
                MenuFootnote("Notcher \(Bundle.appVersion)\nA notch for every display, a dock to match, and rounded screen corners.")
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
