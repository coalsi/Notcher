//
//  CodexModule.swift
//  Notcher
//
//  Shows ChatGPT Codex usage in a notch, beside Claude's and in the same form.
//  One widget, which can be on any number of displays; each display keeps its
//  own choice of what to show.
//

import SwiftUI
import Combine

@MainActor
final class CodexModule: NotchModule {
    private let monitor = CodexMonitor.shared
    private var settingsByDisplay: [String: CodexSettings] = [:]
    private var subscription: UUID?
    private var cancellables = Set<AnyCancellable>()
    /// The limits last laid out. The notch needs a new layout pass only when
    /// these change, not for every new percentage.
    private var lastShape: [String]?

    init() {
        super.init(id: "codex", name: "Codex", icon: "chevron.left.forwardslash.chevron.right")

        monitor.$usage
            .receive(on: RunLoop.main)
            .sink { [weak self] usage in
                guard let self else { return }
                self.objectWillChange.send()
                let shape = usage.reading?.limits().map(\.id) ?? []
                if shape != self.lastShape {
                    self.lastShape = shape
                    self.setNeedsReconcile()
                }
            }
            .store(in: &cancellables)
    }

    /// This display's settings, created on first use.
    func settings(for display: String) -> CodexSettings {
        if let existing = settingsByDisplay[display] { return existing }
        let settings = CodexSettings(display: display)
        settingsByDisplay[display] = settings
        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.setNeedsReconcile() }
            }
            .store(in: &cancellables)
        return settings
    }

    // MARK: Geometry

    private func layout(for display: String, size: NotchSize) -> CodexLayout {
        CodexLayout(
            usage: monitor.usage,
            settings: settings(for: display),
            size: size,
            showTitle: DisplayConfig.forDisplay(display).showTitles
        )
    }

    override func contentWidth(_ size: NotchSize, on display: String) -> CGFloat {
        layout(for: display, size: size).contentWidth
    }

    override func contentHeight(_ size: NotchSize, on display: String) -> CGFloat {
        layout(for: display, size: size).contentHeight
    }

    override var slotAlignment: Alignment { .topLeading }

    override func makeContentView(on display: String) -> AnyView {
        AnyView(CodexView(
            monitor: monitor,
            settings: settings(for: display),
            config: DisplayConfig.forDisplay(display)
        ))
    }

    // MARK: Polling lifecycle

    override func moduleDidBecomeVisible() {
        guard subscription == nil else { return }
        subscription = monitor.subscribe()
    }

    override func moduleDidBecomeHidden() {
        guard let token = subscription else { return }
        monitor.unsubscribe(token)
        subscription = nil
    }

    // MARK: Menu presentation

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        switch monitor.usage {
        case .missing:
            return ModuleStatus("Codex has not run here", tone: .warning)
        case .empty:
            return notchStatus(on: display, detail: "No usage data")
        case .reading(let reading):
            guard let limit = reading.fullestLimit() else {
                return notchStatus(on: display, detail: "No usage data")
            }
            return notchStatus(on: display, detail: "\(limit.label) \(Int(limit.percent.rounded()))%")
        }
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(CodexDetail(module: self, display: display))
    }
}

// MARK: - Settings page

private struct CodexDetail: View {
    @ObservedObject var module: CodexModule
    let display: String
    @ObservedObject private var settings: CodexSettings
    @ObservedObject private var monitor = CodexMonitor.shared

    init(module: CodexModule, display: String) {
        self.module = module
        self.display = display
        self.settings = module.settings(for: display)
    }

    var body: some View {
        NotchPlacementSection(module: module, display: display)

        MenuSection("Shown on this display") {
            MenuToggle(
                label: "Session (5-hour)",
                isOn: $settings.showSession,
                help: "Shown when your ChatGPT plan has a 5-hour limit."
            )
            MenuToggle(label: "Weekly (7-day)", isOn: $settings.showWeekly)
            MenuToggle(
                label: "Usage bars",
                isOn: $settings.showBars,
                help: "A fill bar under each percentage: amber from 75% used, red from 90%."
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
            switch monitor.usage {
            case .missing:
                MenuFootnote("Codex has not run on this Mac, so there is nothing to read yet.")
            case .empty:
                MenuFootnote("No usage record yet. One appears after Codex's next reply.")
            case .reading(let reading):
                ForEach(reading.limits()) { limit in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(limit.severity.color)
                            .frame(width: 7, height: 7)
                        Text(limit.label)
                            .font(.system(size: 12))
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
                if let plan = reading.plan {
                    valueRow("Plan", plan.capitalized)
                }
                if let credits = reading.credits, credits.hasCredits {
                    valueRow("Credits", credits.unlimited ? "Unlimited" : credits.balance ?? "—")
                }
            }
        }
        // The widget may be off on every display, with nothing else looking.
        .task { await monitor.refresh() }

        MenuSection("Data") {
            MenuActionRow(label: "Read again now", icon: "arrow.clockwise") {
                Task { await monitor.refresh() }
            }
            if let reading = monitor.usage.reading {
                MenuFootnote("Codex last reported \(Self.when(reading.takenAt)).")
            }
            MenuFootnote("Read from the records Codex keeps on this Mac after each reply. There is no sign-in, and nothing is sent anywhere. Use on another device shows here after Codex's next reply on this Mac.")
        }
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 12))
            Spacer()
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    /// "at 3:40 PM" today, otherwise with the date.
    private static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "at " + date.formatted(date: .omitted, time: .shortened)
            : "on " + date.formatted(date: .abbreviated, time: .shortened)
    }
}
