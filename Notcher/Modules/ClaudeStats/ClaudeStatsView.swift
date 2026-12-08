//
//  ClaudeStatsView.swift
//  Notcher
//
//  The Claude widget's content inside a notch.
//
//  "Claude" sideways at the left, then one column per limit: label, percentage,
//  a bar filled to that percentage, the countdown to reset, and the clock time
//  it resets at. The bar's colour comes from the severity the API reports, so
//  the notch agrees with claude.ai rather than applying its own thresholds.
//

import SwiftUI

/// One usage limit, drawn with the shared stat column.
struct LimitColumn: View {
    let limit: UsageLimit
    let size: NotchSize
    let showBar: Bool
    let showResetTime: Bool
    let pacingMode: PacingDisplayMode

    var body: some View {
        let pacing = pacingMode != .hidden ? limit.pacing() : nil

        NotchStatColumn(
            label: limit.label,
            value: "\(Int(limit.percent.rounded()))%",
            valueColor: limit.severity.color,
            accessory: pacing?.arrow,
            accessoryColor: pacing?.color ?? .clear,
            barFraction: showBar ? limit.percent / 100 : nil,
            barColor: limit.severity.color,
            hasBarRow: showBar,
            detail: pacingMode == .arrowWithTime ? limit.timeRemainingText() : nil,
            footnote: showResetTime ? limit.resetClockText() : nil,
            hasFooterRow: showResetTime,
            size: size
        )
    }
}

struct ClaudeStatsView: View {
    @ObservedObject var manager: ClaudeUsageManager
    @ObservedObject var settings: ClaudeStatsSettings
    @ObservedObject var config: DisplayConfig

    private var size: NotchSize { config.size }

    private var layout: ClaudeStatsLayout {
        ClaudeStatsLayout(usage: manager.usageData, settings: settings, size: size, showTitle: config.showTitles)
    }

    var body: some View {
        TitledWidget(
            title: config.showTitles ? ClaudeStatsLayout.title : nil,
            color: manager.isAuthenticated ? .notchCoral : .notchCoral.opacity(0.6),
            size: size
        ) {
            if manager.isAuthenticated {
                content
            } else {
                placeholder("Open the menu\nto sign in")
            }
        }
        .opacity(manager.isLoading ? 0.75 : 1.0)
        .animation(.easeInOut(duration: 0.2), value: manager.isLoading)
        .animation(.easeInOut(duration: 0.35), value: manager.usageData)
    }

    @ViewBuilder
    private var content: some View {
        if layout.isEmpty {
            placeholder("No usage data")
        } else {
            HStack(spacing: size.statSpacing) {
                // Countdowns and pacing move with the clock, not only with
                // each fetch, so the columns redraw on the minute.
                TimelineView(.everyMinute) { _ in
                    HStack(spacing: size.statSpacing) {
                        ForEach(layout.limits) { limit in
                            LimitColumn(
                                limit: limit,
                                size: size,
                                showBar: settings.showBars,
                                showResetTime: settings.showResetTime,
                                pacingMode: settings.pacingDisplayMode
                            )
                        }
                    }
                }

                // Real credit spend. Absent entirely while it is zero.
                if let spend = layout.spend {
                    if !layout.limits.isEmpty {
                        Rectangle()
                            .fill(Color.notchBeige.opacity(0.15))
                            .frame(width: ClaudeStatsLayout.dividerWidth, height: size.artworkSize * 0.6)
                    }
                    CreditsColumn(spend: spend, size: size, width: layout.creditsWidth)
                }
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.system(size: max(size.titleFontSize - 1, 7), weight: .medium))
            .foregroundColor(.notchBeige.opacity(0.5))
            .lineLimit(2)
            .frame(width: ClaudeStatsLayout.placeholderWidth(size), height: layout.contentHeight, alignment: .leading)
    }
}

/// Extra-usage credit spend.
///
/// Deliberately a step smaller than a stat column in every dimension — the
/// limits are the point of the widget, this is supporting detail. `width` is
/// measured by `ClaudeStatsLayout` from these exact strings so the column hugs
/// its content.
struct CreditsColumn: View {
    let spend: CreditSpend
    let size: NotchSize
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("CREDITS")
                .font(.system(size: size.creditsLabelSize, weight: .semibold))
                .foregroundColor(.notchBeige.opacity(0.45))
                .tracking(0.5)
                .lineLimit(1)

            Text(spend.usedText)
                .font(.system(size: size.creditsValueSize, weight: .semibold, design: .rounded))
                .foregroundColor(.notchBeige.opacity(0.8))
                .lineLimit(1)

            Text(spend.capText)
                .font(.system(size: size.creditsDetailSize))
                .foregroundColor(.notchBeige.opacity(0.35))
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }
}
