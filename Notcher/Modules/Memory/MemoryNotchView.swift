//
//  MemoryNotchView.swift
//  Notcher
//
//  The Local widget's settings, layout and notch content: memory, who is using
//  it, and the AI jobs running on this Mac — each with what it is doing and
//  buttons to stop it or open its page.
//

import SwiftUI

/// What the Local widget shows on one display.
@MainActor
final class MemorySettings: ObservableObject {
    static let scope = "memory"

    let display: String
    private let defaults: DisplayDefaults

    /// The list of apps using the most memory.
    @Published var showTopApps: Bool { didSet { defaults.set(showTopApps, "showTopApps") } }
    /// Show AI jobs as columns beside the memory column.
    @Published var showJobs: Bool { didSet { defaults.set(showJobs, "showJobs") } }
    /// How many job columns to show before collapsing the rest into "+N".
    @Published var maxJobs: Int { didSet { defaults.set(maxJobs, "maxJobs") } }
    /// Under a job: "idle 2 h" or "working", rather than how long it has run.
    @Published var showActivity: Bool { didSet { defaults.set(showActivity, "showActivity") } }
    /// A Stop button under each job.
    @Published var showStop: Bool { didSet { defaults.set(showStop, "showStop") } }
    /// A button that opens the job's own page, for jobs that have one.
    @Published var showOpen: Bool { didSet { defaults.set(showOpen, "showOpen") } }
    /// Swap in use, as a second line under Memory.
    @Published var showSwapLine: Bool { didSet { defaults.set(showSwapLine, "showSwapLine") } }
    @Published var showSwap: Bool { didSet { defaults.set(showSwap, "showSwap") } }
    @Published var showDisk: Bool { didSet { defaults.set(showDisk, "showDisk") } }

    init(display: String) {
        self.display = display
        defaults = DisplayDefaults(display: display, scope: Self.scope)

        showTopApps = defaults.bool("showTopApps", default: true)
        showJobs = defaults.bool("showJobs", default: true)
        let saved = defaults.integer("maxJobs") ?? 2
        maxJobs = (1...3).contains(saved) ? saved : 2
        showActivity = defaults.bool("showActivity", default: true)
        showStop = defaults.bool("showStop", default: true)
        showOpen = defaults.bool("showOpen", default: true)
        showSwapLine = defaults.bool("showSwapLine", default: true)
        showSwap = defaults.bool("showSwap", default: false)
        showDisk = defaults.bool("showDisk", default: false)
    }
}

/// Decides what the Local widget shows and how much room it needs. The view
/// and the notch host both read it, so the two always agree.
@MainActor
struct MemoryWidgetLayout {
    let size: NotchSize
    let showTitle: Bool
    let showSwap: Bool
    let showDisk: Bool
    let showSwapLine: Bool
    let showActivity: Bool
    let showStop: Bool
    let showOpen: Bool
    /// Jobs drawn as columns, heaviest first.
    let jobs: [MonitorJob]
    /// Jobs left over, summarised as "+N".
    let hiddenJobCount: Int
    /// Rows of the "using most" list. Empty when the list is off.
    let apps: [MemoryGroup]

    init(snapshot: SystemSnapshot, settings: MemorySettings, size: NotchSize, showTitle: Bool) {
        self.size = size
        self.showTitle = showTitle
        showSwap = settings.showSwap
        showDisk = settings.showDisk
        showSwapLine = settings.showSwapLine
        showActivity = settings.showActivity
        showStop = settings.showStop
        showOpen = settings.showOpen

        let all = settings.showJobs ? snapshot.jobs : []
        jobs = Array(all.prefix(settings.maxJobs))
        hiddenJobCount = all.count - jobs.count

        // The last row holds a job's buttons or the swap line, and the list
        // gets a fourth entry out of the same height.
        let footer = settings.showSwapLine
            || (!jobs.isEmpty && (settings.showStop || (settings.showOpen && jobs.contains { $0.webURL != nil })))
        hasFooterRow = footer
        apps = settings.showTopApps ? Array(snapshot.groups.prefix(footer ? 4 : 3)) : []
    }

    /// Runs sideways up the widget's left edge: these are the models run on
    /// this Mac, as opposed to the cloud ones the Claude widget reports on.
    static let title = "Local"

    /// Whether columns carry the optional last row.
    let hasFooterRow: Bool

    /// Number of app rows the list has room for, whether or not they are filled.
    var appRowCount: Int { hasFooterRow ? 4 : 3 }
    var showsApps: Bool { !apps.isEmpty }

    /// Memory, then optional swap and disk, then one per job.
    var columnCount: Int { 1 + (showSwap ? 1 : 0) + (showDisk ? 1 : 0) + jobs.count }

    var moreWidth: CGFloat { hiddenJobCount > 0 ? size.titleFontSize * 2.4 : 0 }

    var contentHeight: CGFloat { size.statBlockHeight(bar: true, footer: hasFooterRow) }

    var contentWidth: CGFloat {
        // Counted the way the view lays it out: the title, then every item
        // with `statSpacing` between neighbours.
        var items = columnCount
        var width = CGFloat(columnCount) * size.columnWidth
        if showsApps {
            items += 1
            width += size.appListWidth
        }
        if hiddenJobCount > 0 {
            items += 1
            width += moreWidth
        }
        width += CGFloat(max(items - 1, 0)) * size.statSpacing
        return width + (showTitle ? size.sideTitleAllowance : 0)
    }

    /// What the notch's size depends on. The widget asks for a new layout pass
    /// only when this changes, not on every three-second reading.
    var signature: [Int] {
        [columnCount, hiddenJobCount > 0 ? 1 : 0, showsApps ? 1 : 0, hasFooterRow ? 1 : 0, showTitle ? 1 : 0]
    }
}

struct MemoryNotchView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings: MemorySettings
    @ObservedObject var config: DisplayConfig
    @EnvironmentObject private var interaction: NotchInteraction

    private var size: NotchSize { config.size }

    var body: some View {
        let snapshot = monitor.snapshot
        let layout = MemoryWidgetLayout(
            snapshot: snapshot, settings: settings, size: size, showTitle: config.showTitles
        )

        TitledWidget(title: layout.showTitle ? MemoryWidgetLayout.title : nil, size: size) {
            HStack(alignment: .top, spacing: size.statSpacing) {
                NotchStatColumn(
                    label: "Memory",
                    value: "\(snapshot.usedPercent)%",
                    valueColor: snapshot.pressureColor,
                    barFraction: snapshot.usedFraction,
                    barColor: snapshot.pressureColor,
                    detail: String(format: "%.0f GB free", snapshot.freeGB),
                    footnote: layout.showSwapLine ? String(format: "swap %.1f GB", snapshot.swapGB) : nil,
                    // Swap in use is the early sign of memory running short.
                    footnoteColor: snapshot.swapGB >= 1 ? .notchAmber.opacity(0.85) : .notchBeige.opacity(0.45),
                    hasFooterRow: layout.hasFooterRow,
                    size: size
                )

                if layout.showSwap {
                    NotchStatColumn(
                        label: "Swap",
                        value: String(format: "%.1f GB", snapshot.swapGB),
                        valueColor: snapshot.swapGB >= 1 ? .notchAmber : .notchBeige,
                        // Shown against physical memory: a full bar means as much
                        // has been swapped out as the machine has RAM.
                        barFraction: snapshot.totalGB > 0 ? min(1, snapshot.swapGB / snapshot.totalGB) : 0,
                        barColor: .notchAmber,
                        detail: "swapped out",
                        hasFooterRow: layout.hasFooterRow,
                        size: size
                    )
                }

                if layout.showDisk {
                    NotchStatColumn(
                        label: "Disk",
                        value: String(format: "%.0f GB", snapshot.diskFreeGB),
                        valueColor: snapshot.diskUsedFraction >= 0.9 ? .notchAlert : .notchBeige,
                        barFraction: snapshot.diskUsedFraction,
                        barColor: snapshot.diskUsedFraction >= 0.9 ? .notchAlert : .notchTeal,
                        detail: String(format: "free of %.0f", snapshot.diskTotalGB),
                        hasFooterRow: layout.hasFooterRow,
                        size: size
                    )
                }

                if layout.showsApps {
                    AppList(apps: layout.apps, rowCount: layout.appRowCount, height: layout.contentHeight, size: size)
                }

                ForEach(layout.jobs) { job in
                    jobColumn(job, layout: layout, totalGB: snapshot.totalGB)
                }

                if layout.hiddenJobCount > 0 {
                    Text("+\(layout.hiddenJobCount)")
                        .font(.system(size: size.titleFontSize, weight: .semibold, design: .rounded))
                        .foregroundColor(.notchBeige.opacity(0.5))
                        .frame(width: layout.moreWidth, height: layout.contentHeight, alignment: .leading)
                }
            }
        }
        // By the percent shown: animating every tenth of a gigabyte would keep
        // the notch redrawing for a bar that moves less than a pixel.
        .animation(.easeInOut(duration: 0.35), value: snapshot.usedPercent)
    }

    // MARK: Jobs

    private func jobColumn(_ job: MonitorJob, layout: MemoryWidgetLayout, totalGB: Double) -> some View {
        let prefix = "\(MemoryModule.moduleID)/"
        let stop = prefix + MemoryModule.stopControl(job.id)
        let open = prefix + MemoryModule.openControl(job.id)
        let area = prefix + MemoryModule.areaControl(job.id)

        let canOpen = layout.showOpen && job.webURL != nil
        let controls: AnyView? = (layout.showStop || canOpen) ? AnyView(
            HStack(spacing: 4) {
                if layout.showStop {
                    NotchPill(
                        text: interaction.armed == stop ? "Sure?" : "Stop",
                        style: interaction.armed == stop ? .armed : .normal,
                        isHovered: interaction.hovered == stop,
                        size: size
                    )
                    .notchControl(stop, kind: .confirmButton)
                }
                if canOpen {
                    NotchPill(symbol: "arrow.up.right", isHovered: interaction.hovered == open, size: size)
                        .notchControl(open)
                }
            }
        ) : nil

        // Any of this job's controls under the pointer lights the column up.
        let isHovered = [stop, open, area].contains(interaction.hovered ?? "")

        return NotchStatColumn(
            label: job.shortName,
            value: String(format: "%.1f GB", job.memGB),
            valueColor: job.tint.color,
            // Progress when the job reports it, otherwise its share of memory.
            barFraction: job.progress ?? (totalGB > 0 ? job.memGB / totalGB : 0),
            barColor: job.tint.color,
            detail: layout.showActivity ? job.shortDetail : SystemProbe.shortDuration(minutes: job.uptimeMinutes),
            // Idle for a good while: worth a second look, and probably a Stop.
            detailColor: layout.showActivity && job.isIdleLong ? .notchAmber.opacity(0.9) : .notchBeige.opacity(0.45),
            controls: controls,
            hasFooterRow: layout.hasFooterRow,
            size: size
        )
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.08 : 0))
                .padding(.horizontal, -5)
                .padding(.vertical, -2)
        )
        // The whole column keeps the notch solid, so the buttons can be seen
        // and aimed at rather than fading out from under the pointer.
        .notchControl(area, kind: .area)
    }
}

// MARK: - Pieces

/// The apps using the most memory: a heading, then one row each.
private struct AppList: View {
    let apps: [MemoryGroup]
    let rowCount: Int
    let height: CGFloat
    let size: NotchSize

    private var labelSize: CGFloat { max(size.titleFontSize - 1, 7) }
    private var rowSize: CGFloat { max(size.titleFontSize - 2, 6.5) }

    var body: some View {
        let rowHeight = (height - size.labelRowHeight) / CGFloat(rowCount)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("USING MOST")
                    .tracking(0.5)
                Spacer(minLength: 0)
                Text("GB")
            }
            .font(.system(size: labelSize, weight: .semibold))
            .foregroundColor(.notchBeige.opacity(0.55))
            .lineLimit(1)
            .frame(height: size.labelRowHeight)

            ForEach(apps) { app in
                HStack(spacing: 4) {
                    Text(app.name)
                        .font(.system(size: rowSize, weight: .medium))
                        .foregroundColor(app.tint?.color ?? .notchBeige.opacity(0.8))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Text(String(format: "%.1f", app.gb))
                        .font(.system(size: rowSize, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(app.tint?.color ?? .notchBeige.opacity(0.8))
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(height: rowHeight)
            }
        }
        .frame(width: size.appListWidth, height: height, alignment: .topLeading)
    }
}

/// A small button in a notch: a word or a symbol in a capsule. It only draws
/// itself — `notchControl` is what makes it clickable.
struct NotchPill: View {
    enum Style { case normal, armed }

    var text: String?
    var symbol: String?
    var style: Style = .normal
    var isHovered = false
    let size: NotchSize

    private var fontSize: CGFloat { max(size.titleFontSize - 2, 6.5) }
    private var height: CGFloat { size.footerRowHeight - 3 }

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(.system(size: fontSize, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, fontSize * 0.7)
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: fontSize - 1, weight: .heavy))
                    .frame(width: height + 4)
            }
        }
        .foregroundColor(style == .armed ? .white : .notchBeige.opacity(isHovered ? 1 : 0.85))
        .frame(height: height)
        .background(
            Capsule().fill(
                style == .armed
                    ? Color.notchAlert
                    : Color.white.opacity(isHovered ? 0.3 : 0.16)
            )
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.12), value: style == .armed)
    }
}
