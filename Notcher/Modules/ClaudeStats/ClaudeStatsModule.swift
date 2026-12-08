//
//  ClaudeStatsModule.swift
//  Notcher
//
//  Shows Claude usage in a notch. One widget, which can be on any number of
//  displays; each display keeps its own choice of what to show.
//

import SwiftUI
import Combine

@MainActor
final class ClaudeStatsModule: NotchModule {
    private let manager = ClaudeUsageManager.shared
    private let shared = ClaudeSharedSettings.shared
    private var settingsByDisplay: [String: ClaudeStatsSettings] = [:]
    private var subscriptionToken: UUID?
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(id: "claude", name: "Claude", icon: "chart.bar.fill")

        // The menu shows live usage and sign-in state, so republish when the
        // shared manager changes.
        manager.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                // New usage data can change which columns are visible, and so
                // how wide the notch needs to be.
                Task { @MainActor in self?.setNeedsReconcile() }
            }
            .store(in: &cancellables)

        shared.objectWillChange
            .sink { [weak self] _ in
                // objectWillChange fires before the value lands, so read it next tick.
                Task { @MainActor in self?.syncPollingInterval() }
            }
            .store(in: &cancellables)
    }

    /// This display's settings, created on first use.
    ///
    /// Any change routes through the registry's reconcile pass: geometry
    /// changes resize the existing window, the rest only affect SwiftUI.
    func settings(for display: String) -> ClaudeStatsSettings {
        if let existing = settingsByDisplay[display] { return existing }
        let settings = ClaudeStatsSettings(display: display)
        settingsByDisplay[display] = settings
        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.setNeedsReconcile() }
            }
            .store(in: &cancellables)
        return settings
    }

    // MARK: Geometry

    // Both this and the view derive their size from ClaudeStatsLayout, so the
    // room the notch reserves always matches what the widget draws.
    private func layout(for display: String, size: NotchSize) -> ClaudeStatsLayout {
        ClaudeStatsLayout(
            usage: manager.usageData,
            settings: settings(for: display),
            size: size,
            showTitle: DisplayConfig.forDisplay(display).showTitles
        )
    }

    override func contentWidth(_ size: NotchSize, on display: String) -> CGFloat {
        let layout = layout(for: display, size: size)
        guard manager.isAuthenticated else {
            return ClaudeStatsLayout.placeholderWidth(size) + (layout.showTitle ? size.sideTitleAllowance : 0)
        }
        return layout.contentWidth
    }

    override func contentHeight(_ size: NotchSize, on display: String) -> CGFloat {
        layout(for: display, size: size).contentHeight
    }

    override var slotAlignment: Alignment { .topLeading }

    override func makeContentView(on display: String) -> AnyView {
        AnyView(ClaudeStatsView(
            manager: manager,
            settings: settings(for: display),
            config: DisplayConfig.forDisplay(display)
        ))
    }

    // MARK: Polling lifecycle

    /// Subscribe only while the widget is on screen somewhere, so a hidden
    /// widget costs nothing.
    override func moduleDidBecomeVisible() {
        guard subscriptionToken == nil else { return }
        subscriptionToken = manager.subscribe(interval: shared.refreshInterval.seconds)
    }

    override func moduleDidBecomeHidden() {
        guard let token = subscriptionToken else { return }
        manager.unsubscribe(token)
        subscriptionToken = nil
    }

    private func syncPollingInterval() {
        guard let token = subscriptionToken else { return }
        manager.update(token: token, interval: shared.refreshInterval.seconds)
    }

    // MARK: Menu presentation

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        guard manager.isAuthenticated else {
            return ModuleStatus("Not signed in", tone: .warning)
        }
        // Lead with whichever cap is actually binding, since that is the one
        // worth knowing about at a glance.
        guard let limit = manager.usageData.bindingLimit else {
            return notchStatus(on: display, detail: "No usage data")
        }
        return notchStatus(on: display, detail: "\(limit.label) \(Int(limit.percent.rounded()))%")
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(ClaudeStatsDetail(module: self, display: display))
    }

    var usageManager: ClaudeUsageManager { manager }
}

// MARK: - Settings page

private struct ClaudeStatsDetail: View {
    @ObservedObject var module: ClaudeStatsModule
    let display: String
    @ObservedObject private var settings: ClaudeStatsSettings
    @ObservedObject private var shared = ClaudeSharedSettings.shared
    @ObservedObject private var manager: ClaudeUsageManager
    @ObservedObject private var history = SpendHistory.shared

    init(module: ClaudeStatsModule, display: String) {
        self.module = module
        self.display = display
        self.settings = module.settings(for: display)
        self.manager = module.usageManager
    }

    /// Names the actual model when the API has told us one.
    private var modelToggleLabel: String {
        if let model = manager.usageData.modelLimits.first {
            return "\(model.label) limit"
        }
        return "Per-model limit"
    }

    var body: some View {
        NotchPlacementSection(module: module, display: display)

        MenuSection("Shown on this display") {
            MenuToggle(label: "Session (5-hour)", isOn: $settings.showSession)
            MenuToggle(label: "Weekly (7-day)", isOn: $settings.showWeekly)
            MenuToggle(
                label: modelToggleLabel,
                isOn: $settings.showModelLimit,
                help: "The per-model cap reported by Claude. The model shown follows whatever the API reports."
            )
            MenuToggle(
                label: "Usage bars",
                isOn: $settings.showBars,
                help: "A fill bar under each percentage, tinted by Claude’s own severity."
            )
            MenuToggle(
                label: "Reset time",
                isOn: $settings.showResetTime,
                help: "The clock time each limit resets at, as a last line under the countdown."
            )

            MenuRow("Pacing") {
                Picker("", selection: $settings.pacingDisplayMode) {
                    ForEach(PacingDisplayMode.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }
        }

        MenuSection("Current limits") {
            if manager.usageData.limits.isEmpty {
                MenuFootnote("No usage data yet.")
            } else {
                ForEach(manager.usageData.limits) { limit in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(limit.severity.color)
                            .frame(width: 7, height: 7)
                        Text(limit.label)
                            .font(.system(size: 12))
                        if limit.isActive {
                            Text("binding")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text("\(Int(limit.percent.rounded()))%")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        if let time = limit.timeRemainingText() {
                            Text(time)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }

            if !manager.usageData.productBreakdown.isEmpty {
                Divider()
                Text("This week by product")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                ForEach(manager.usageData.productBreakdown) { product in
                    HStack {
                        Text(product.name).font(.system(size: 12))
                        Spacer()
                        Text("\(Int(product.percent.rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(product.percent > 0 ? .primary : .tertiary)
                    }
                }
            }

            MenuFootnote("Claude reports percentages and reset times only \u{2014} token counts are not available from its usage API.")
        }

        MenuSection("Data") {
            MenuRow("Refresh every") {
                Picker("", selection: $shared.refreshInterval) {
                    ForEach(RefreshInterval.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }

            MenuActionRow(label: "Refresh now", icon: "arrow.clockwise") {
                manager.refreshNow()
            }

            if let updated = manager.usageData.lastUpdated {
                MenuFootnote("Last updated \(updated.formatted(date: .omitted, time: .shortened)).")
            }

            if let error = manager.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if let spend = manager.usageData.spend {
            MenuSection("Usage credits") {
                HStack {
                    Text("Spent this month").font(.system(size: 12))
                    Spacer()
                    Text(spend.usedText).font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                HStack {
                    Text("Monthly spend limit").font(.system(size: 12))
                    Spacer()
                    Text(spend.limitText)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let status = spend.statusText {
                    Label(status, systemImage: "exclamationmark.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(manager.usageData.allowances) { allowance in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Other dollar allowance").font(.system(size: 12))
                            Spacer()
                            Text("\(allowance.usedText) of \(allowance.limitText)")
                                .font(.system(size: 12).monospacedDigit())
                        }
                        Text([allowance.resetText, "likely promotional credit — unlabelled by Claude"].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }

                if !history.months.isEmpty {
                    Divider()
                    Text("Monthly spend history")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    ForEach(history.months) { month in
                        HStack {
                            Text(month.title).font(.system(size: 12))
                            Spacer()
                            Text(month.amountText).font(.system(size: 12).monospacedDigit())
                        }
                    }
                    MenuFootnote("Recorded by Notcher from October 2026 onward. Earlier months are not available from Claude.")
                }

                MenuActionRow(label: "Manage on claude.ai", icon: "arrow.up.right.square") {
                    if let url = URL(string: "https://claude.ai/settings/usage") {
                        NSWorkspace.shared.open(url)
                    }
                }
                MenuFootnote("Limits and purchases are changed on claude.ai. Notcher only reads usage.")
            }
        }

        MenuSection("Account") {
            if manager.isAuthenticated {
                if manager.credentialRejected {
                    Label("Claude is rejecting the saved key", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    MenuFootnote("The key is still saved and Notcher keeps retrying — this often clears on its own. Sign in again only if it persists.")
                    MenuActionRow(label: "Sign in again", icon: "key.fill") {
                        ClaudeSignInWindow.shared.show(manager: manager)
                    }
                } else {
                    Label("Signed in", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.green)
                }
                if manager.credentialUnsaved {
                    MenuFootnote("The key could not be saved to your Keychain, so Notcher will ask for it again after it restarts. The log has the reason.")
                }
                MenuActionRow(
                    label: "Sign out",
                    icon: "rectangle.portrait.and.arrow.right",
                    isDestructive: true
                ) {
                    manager.signOut()
                }
            } else {
                Label("Not signed in", systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                MenuActionRow(label: "Sign in to Claude", icon: "key.fill") {
                    ClaudeSignInWindow.shared.show(manager: manager)
                }
            }
            MenuFootnote("One account and one connection, shared by every display.")
        }
    }
}
