//
//  MemoryModule.swift
//  Notcher
//
//  The Local widget: memory, who is using it, and the AI jobs running on this
//  Mac.
//
//  The notch shows the readings and, under each job, a Stop button and a
//  button that opens the job's own page. This module's page in the menu has
//  the same controls with the full story beside them.
//

import SwiftUI
import Combine

@MainActor
final class MemoryModule: NotchModule {
    static let moduleID = "memory"

    // Control names, shared by the notch view that draws the controls and
    // `performNotchControl`, which receives the clicks.
    static func stopControl(_ pid: Int32) -> String { "stop:\(pid)" }
    static func openControl(_ pid: Int32) -> String { "open:\(pid)" }
    static func areaControl(_ pid: Int32) -> String { "job:\(pid)" }

    private let monitor = SystemMonitor.shared
    private var settingsByDisplay: [String: MemorySettings] = [:]
    private var subscription: UUID?
    private var cancellables = Set<AnyCancellable>()
    private var lastSignature: [String: [Int]] = [:]

    init() {
        super.init(id: Self.moduleID, name: "Memory", icon: "memorychip")

        // Readings arrive every few seconds, but a notch only needs a new
        // layout pass when its shape changes — e.g. a job starts.
        monitor.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                self.objectWillChange.send()
                let signature = self.signature(for: snapshot)
                if signature != self.lastSignature {
                    self.lastSignature = signature
                    self.setNeedsReconcile()
                }
            }
            .store(in: &cancellables)
    }

    /// This display's settings, created on first use.
    func settings(for display: String) -> MemorySettings {
        if let existing = settingsByDisplay[display] { return existing }
        let settings = MemorySettings(display: display)
        settingsByDisplay[display] = settings
        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.objectWillChange.send()
                    self?.setNeedsReconcile()
                }
            }
            .store(in: &cancellables)
        return settings
    }

    private func layout(for display: String, size: NotchSize, snapshot: SystemSnapshot? = nil) -> MemoryWidgetLayout {
        MemoryWidgetLayout(
            snapshot: snapshot ?? monitor.snapshot,
            settings: settings(for: display),
            size: size,
            showTitle: DisplayConfig.forDisplay(display).showTitles
        )
    }

    /// What each display's notch size depends on, by display.
    private func signature(for snapshot: SystemSnapshot) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for display in enabledDisplays {
            result[display] = layout(
                for: display, size: DisplayConfig.forDisplay(display).size, snapshot: snapshot
            ).signature
        }
        return result
    }

    override func contentWidth(_ size: NotchSize, on display: String) -> CGFloat {
        layout(for: display, size: size).contentWidth
    }

    override func contentHeight(_ size: NotchSize, on display: String) -> CGFloat {
        layout(for: display, size: size).contentHeight
    }

    override var slotAlignment: Alignment { .topLeading }

    override func makeContentView(on display: String) -> AnyView {
        AnyView(MemoryNotchView(
            monitor: monitor,
            settings: settings(for: display),
            config: DisplayConfig.forDisplay(display)
        ))
    }

    override func moduleDidBecomeVisible() {
        guard subscription == nil else { return }
        subscription = monitor.subscribe()
    }

    override func moduleDidBecomeHidden() {
        guard let token = subscription else { return }
        monitor.unsubscribe(token)
        subscription = nil
    }

    // MARK: Notch controls

    override func performNotchControl(_ control: String, on display: String) {
        let parts = control.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let pid = Int32(parts[1]), let job = monitor.job(pid: pid) else { return }

        switch parts[0] {
        case "stop": monitor.stop(job)
        case "open": monitor.open(job)
        default: break
        }
    }

    // MARK: Menu presentation

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        let snapshot = monitor.snapshot
        guard snapshot.totalGB > 0 else { return notchStatus(on: display, detail: nil) }

        var text = "\(snapshot.usedPercent)% used"
        let jobs = snapshot.jobs
        if jobs.count == 1 {
            text += " · \(jobs[0].shortName) \(jobs[0].shortDetail)"
        } else if jobs.count > 1 {
            let idle = jobs.filter { $0.activity == .idle }.count
            text += " · \(jobs.count) jobs" + (idle > 0 ? ", \(idle) idle" : "")
        }
        return notchStatus(on: display, detail: text)
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(MemoryDetail(module: self, display: display))
    }
}

// MARK: - Settings page

private struct MemoryDetail: View {
    @ObservedObject var module: MemoryModule
    let display: String
    @ObservedObject private var settings: MemorySettings
    @ObservedObject private var monitor = SystemMonitor.shared

    /// Keeps readings live while this page is open, even with the widget off.
    @State private var subscription: UUID?

    init(module: MemoryModule, display: String) {
        self.module = module
        self.display = display
        self.settings = module.settings(for: display)
    }

    var body: some View {
        let snapshot = monitor.snapshot

        Group {
            NotchPlacementSection(module: module, display: display)

            MenuSection("AI jobs") {
                if snapshot.jobs.isEmpty {
                    MenuFootnote("Nothing running. AI tools appear here while they run, along with any other command-line process using 4 GB or more.")
                }
                ForEach(snapshot.jobs) { job in
                    JobRow(
                        job: job,
                        totalGB: snapshot.totalGB,
                        onOpen: { monitor.open(job) },
                        onFree: { monitor.freeMemory(job) },
                        onStop: { monitor.stop(job) }
                    )
                }
                if snapshot.jobs.filter(\.isKnown).count > 1 {
                    ConfirmButton(title: "Stop all AI jobs", confirmTitle: "Click again to stop all") {
                        monitor.stopAllKnownJobs()
                    }
                }
                if !snapshot.jobs.isEmpty {
                    MenuFootnote("Stop asks the process to quit, which also frees everything it holds. Start it again the way you did before.")
                }
            }

            MenuSection("Shown on this display") {
                MenuToggle(label: "Apps using the most memory", isOn: $settings.showTopApps)
                MenuToggle(label: "AI jobs", isOn: $settings.showJobs,
                           help: "AI tools, and any other command-line process using 4 GB or more.")
                if settings.showJobs {
                    MenuRow("Jobs shown") {
                        Picker("", selection: $settings.maxJobs) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                            Text("3").tag(3)
                        }
                        .pickerStyle(.menu)
                    }
                    MenuToggle(label: "Idle or working, under each job", isOn: $settings.showActivity,
                               help: "Off shows how long the job has been running instead.")
                    MenuToggle(label: "Stop button", isOn: $settings.showStop,
                               help: "Click once, then again on “Sure?” to stop the job.")
                    MenuToggle(label: "Open button (↗)", isOn: $settings.showOpen,
                               help: "Opens the tool’s own page in your browser, for tools that have one.")
                }
                MenuToggle(label: "Swap, under Memory", isOn: $settings.showSwapLine)
                MenuToggle(label: "Swap column", isOn: $settings.showSwap)
                MenuToggle(label: "Disk space column", isOn: $settings.showDisk)
                MenuFootnote("The pointer makes the notch see-through everywhere except over a job, so its buttons stay visible and clickable.")
            }

            MenuSection("Memory") {
                HStack(spacing: 6) {
                    Circle().fill(snapshot.pressureColor).frame(width: 7, height: 7)
                    Text("Pressure: \(snapshot.pressureText)").font(.system(size: 12))
                    Spacer()
                    Text("\(snapshot.usedPercent)%")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                MenuBar(fraction: snapshot.usedFraction, color: snapshot.pressureColor, height: 6)
                infoRow("Used", String(format: "%.0f GB of %.0f", snapshot.usedGB, snapshot.totalGB))
                infoRow("Free", String(format: "%.0f GB", snapshot.freeGB))
                infoRow("Swap", String(format: "%.1f GB", snapshot.swapGB))
                infoRow("Disk", String(format: "%.0f GB free of %.0f", snapshot.diskFreeGB, snapshot.diskTotalGB))
            }

            MenuSection("What is using it") {
                if snapshot.groups.isEmpty {
                    MenuFootnote("Reading…")
                }
                let largest = snapshot.groups.first?.gb ?? 1
                ForEach(snapshot.groups) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(group.name).font(.system(size: 12))
                            Spacer()
                            Text(String(format: "%.1f GB", group.gb))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        MenuBar(fraction: largest > 0 ? group.gb / largest : 0,
                                color: group.tint?.color ?? .secondary, height: 3)
                    }
                }
                MenuFootnote("Each app counts everything it launched, the way Activity Monitor groups them. “macOS” is the system itself plus memory that cannot be attributed to an app.")
            }
        }
        .onAppear { if subscription == nil { subscription = monitor.subscribe() } }
        .onDisappear {
            if let token = subscription { monitor.unsubscribe(token) }
            subscription = nil
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 12))
            Spacer()
            Text(value).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// One job: what it is, what it holds, what it is doing, and what can be done
/// about it.
private struct JobRow: View {
    let job: MonitorJob
    let totalGB: Double
    let onOpen: () -> Void
    let onFree: () -> Void
    let onStop: () -> Void

    /// Where it came from and how to reach it, for the small print.
    private var facts: String {
        var parts: [String] = []
        if let startedBy = job.startedBy { parts.append("started by \(startedBy)") }
        if let port = job.port { parts.append("port \(port)") }
        parts.append("process \(job.id)")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(job.tint.color).frame(width: 7, height: 7)
                Text(job.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(String(format: "%.1f GB", job.memGB))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
            }

            MenuBar(fraction: job.progress ?? (totalGB > 0 ? job.memGB / totalGB : 0),
                    color: job.tint.color, height: 4)

            HStack(spacing: 5) {
                if job.activity != .unknown {
                    Text(job.activity == .working ? "WORKING" : "IDLE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(job.isIdleLong ? Color.orange : Color.secondary)
                        .background(Capsule().fill((job.isIdleLong ? Color.orange : Color.primary).opacity(0.14)))
                }
                Text(job.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let note = job.note {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(facts)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            HStack(spacing: 6) {
                if job.webURL != nil {
                    PillButton(title: "Open", icon: "arrow.up.right", action: onOpen)
                        .help("Open its page in your browser")
                }
                if job.canFreeMemory {
                    PillButton(title: "Free memory", icon: "arrow.down.to.line", action: onFree)
                        .help("Unload its models and keep it running")
                }
                Spacer(minLength: 0)
                ConfirmButton(title: "Stop", confirmTitle: "Confirm", compact: true, action: onStop)
            }
            .padding(.top, 1)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// A small capsule button for the menu.
private struct PillButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 8.5, weight: .bold))
                Text(title).font(.system(size: 10.5, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(Color.primary.opacity(0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A button that needs a second click within a few seconds, so a job is never
/// stopped by a stray click.
private struct ConfirmButton: View {
    let title: String
    let confirmTitle: String
    var compact = false
    let action: () -> Void

    @State private var armed = false
    @State private var disarm: Task<Void, Never>?

    var body: some View {
        Button {
            if armed {
                disarm?.cancel()
                armed = false
                action()
            } else {
                armed = true
                disarm?.cancel()
                disarm = Task {
                    try? await Task.sleep(for: .seconds(4))
                    if !Task.isCancelled { armed = false }
                }
            }
        } label: {
            Text(armed ? confirmTitle : title)
                .font(.system(size: compact ? 10.5 : 12, weight: .semibold))
                .padding(.horizontal, compact ? 8 : 10)
                .padding(.vertical, compact ? 2.5 : 5)
                .frame(maxWidth: compact ? nil : .infinity)
                .foregroundStyle(armed ? Color.white : Color.primary)
                .background(Capsule().fill(armed ? Color.red : Color.primary.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The notch's bar for the menu: as wide as its row, on a track that suits a
/// background that is not black.
private struct MenuBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            UsageBar(percent: fraction * 100, color: color, width: geometry.size.width, height: height,
                     track: Color.primary.opacity(0.12))
        }
        .frame(height: height)
    }
}
