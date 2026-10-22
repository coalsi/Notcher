//
//  ClaudeStatsModule.swift
//  Notcher
//
//  Shows Claude usage in a notch. Two independent instances (slots) can run on
//  different displays, each with its own settings.
//

import SwiftUI
import Combine

@MainActor
final class ClaudeStatsModule: NotchModule {
    let slot: ClaudeStatsSlot
    let settings: ClaudeStatsSettings

    private let manager = ClaudeUsageManager.shared
    private var subscriptionToken: UUID?
    private var cancellables = Set<AnyCancellable>()

    init(slot: ClaudeStatsSlot) {
        self.slot = slot
        self.settings = ClaudeStatsSettings(slot: slot)

        super.init(
            id: slot.moduleID,
            name: slot.displayName,
            icon: "chart.bar.fill",
            displayIDKey: slot.keyPrefix + "displayID"
        )

        // Any settings change routes through the registry's reconcile pass.
        // Geometry changes resize the existing window; the rest only affect
        // SwiftUI, which re-renders on its own.
        settings.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                // objectWillChange fires before the value lands, so read it next tick.
                Task { @MainActor in
                    self.syncPollingInterval()
                    self.setNeedsReconcile()
                }
            }
            .store(in: &cancellables)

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
    }

    // MARK: Geometry

    override func currentMetrics() -> NotchMetrics {
        let preset = settings.sizePreset
        // Width follows the content: the notch grows to fit whatever limits are
        // visible plus its edge insets, and never below the preset's minimum.
        // Both this and the view derive it from ClaudeStatsLayout, so the window
        // can never end up narrower than what is drawn inside it.
        let layout = ClaudeStatsLayout(usage: manager.usageData, settings: settings)
        let width = manager.isAuthenticated
            ? max(preset.minimumWidth, layout.requiredWidth)
            : preset.minimumWidth

        return NotchMetrics(
            width: width,
            // The bar adds a row, so the notch needs the taller variant for it.
            height: settings.showBars ? preset.notchHeightWithBars : preset.notchHeight,
            earSize: preset.earSize,
            // Matches the OS window radius regardless of notch size, so the
            // notch and the windows beside it share one corner.
            bottomCornerRadius: SystemAppearance.windowCornerRadius
        )
    }

    override func makeContentView() -> AnyView {
        AnyView(ClaudeStatsView(manager: manager, settings: settings))
    }

    // MARK: Polling lifecycle

    /// Subscribe only while the notch is actually on screen, so a hidden module
    /// costs nothing.
    override func moduleDidBecomeVisible() {
        guard subscriptionToken == nil else { return }
        subscriptionToken = manager.subscribe(interval: settings.refreshInterval.seconds)
    }

    override func moduleDidBecomeHidden() {
        guard let token = subscriptionToken else { return }
        manager.unsubscribe(token)
        subscriptionToken = nil
    }

    private func syncPollingInterval() {
        guard let token = subscriptionToken else { return }
        manager.update(token: token, interval: settings.refreshInterval.seconds)
    }

    // MARK: Menu presentation

    override var status: ModuleStatus {
        guard isEnabled else { return .off }
        guard manager.isAuthenticated else {
            return notchStatus(detail: "Not signed in")
        }
        // Lead with whichever cap is actually binding, since that is the one
        // worth knowing about at a glance.
        guard let limit = manager.usageData.bindingLimit else {
            return notchStatus(detail: "No usage data")
        }
        return notchStatus(detail: "\(limit.label.lowercased()) \(Int(limit.percent.rounded()))%")
    }

    override var detailView: AnyView {
        AnyView(ClaudeStatsDetail(module: self))
    }

    var usageManager: ClaudeUsageManager { manager }
}

// MARK: - Settings page

private struct ClaudeStatsDetail: View {
    @ObservedObject var module: ClaudeStatsModule
    @ObservedObject private var coordinator = DisplayCoordinator.shared
    @ObservedObject private var settings: ClaudeStatsSettings
    @ObservedObject private var manager: ClaudeUsageManager
    @ObservedObject private var history = SpendHistory.shared

    init(module: ClaudeStatsModule) {
        self.module = module
        self.settings = module.settings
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
        MenuSection("Placement") {
            MenuRow("Display") {
                Picker("", selection: Binding(
                    get: { module.assignedDisplayID },
                    set: { module.assignedDisplayID = $0 }
                )) {
                    ForEach(module.selectableDisplays(coordinator.topology)) { display in
                        Text(display.name).tag(display.id)
                    }
                }
                .pickerStyle(.menu)
            }

            MenuRow("Size") {
                Picker("", selection: $settings.sizePreset) {
                    ForEach(ClaudeStatsSizePreset.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }
        }

        MenuSection("Shown in the notch") {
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
                help: "A fill bar under each percentage, tinted by Claude's own severity."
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
                        if let time = limit.timeRemainingText {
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
                Picker("", selection: $settings.refreshInterval) {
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
            MenuFootnote("Both Claude notches share one account and one connection.")
        }
    }
}
