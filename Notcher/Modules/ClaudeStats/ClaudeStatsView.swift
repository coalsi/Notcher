//
//  ClaudeStatsView.swift
//  Notcher
//
//  The content rendered inside the Claude notch.
//
//  Each limit reads as a small column: heading, percentage, a bar filled to that
//  percentage, and the countdown to reset. The bar's colour comes from the
//  severity the API reports, so the notch agrees with claude.ai rather than
//  applying its own thresholds.
//

import SwiftUI

// MARK: - Palette

extension Color {
    static let claudeCoral = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let claudeCoralLight = Color(red: 0.95, green: 0.60, blue: 0.45)
    static let claudeBeige = Color(red: 0.96, green: 0.93, blue: 0.88)
    static let claudeTeal = Color(red: 0.45, green: 0.75, blue: 0.70)
    static let claudeAmber = Color(red: 0.95, green: 0.70, blue: 0.35)
    static let claudeAlert = Color(red: 0.90, green: 0.40, blue: 0.35)
}

// MARK: - Bar

/// A thin capsule filled to `percent`.
struct UsageBar: View {
    let percent: Double
    let color: Color
    let width: CGFloat
    let height: CGFloat

    private var fraction: Double {
        min(max(percent / 100, 0), 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.claudeBeige.opacity(0.18))

            Capsule()
                .fill(color)
                // A sliver of colour at very low percentages still reads as
                // "started", where a hairline would look like an empty bar.
                .frame(width: max(fraction * width, fraction > 0 ? 3 : 0))
        }
        .frame(width: width, height: height)
    }
}

// MARK: - One limit

/// Heading, percentage with pacing arrow, bar, and countdown.
struct LimitColumn: View {
    let limit: UsageLimit
    let preset: ClaudeStatsSizePreset
    let showBar: Bool
    let pacingMode: PacingDisplayMode

    private var labelSize: CGFloat { max(preset.titleFontSize - 1, 7) }
    private var valueSize: CGFloat { preset.titleFontSize + 5 }
    private var detailSize: CGFloat { max(preset.titleFontSize - 2, 6) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(limit.label.uppercased())
                .font(.system(size: labelSize, weight: .semibold))
                .foregroundColor(.claudeBeige.opacity(0.55))
                .tracking(0.5)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(Int(limit.percent.rounded()))%")
                    .font(.system(size: valueSize, weight: .bold, design: .rounded))
                    .foregroundColor(limit.severity.color)
                    .contentTransition(.numericText())

                if pacingMode != .hidden, let pacing = limit.pacing {
                    Text(pacing.arrow)
                        .font(.system(size: valueSize - 3, weight: .semibold))
                        .foregroundColor(pacing.color)
                }
            }

            if showBar {
                UsageBar(
                    percent: limit.percent,
                    color: limit.severity.color,
                    width: preset.columnWidth,
                    height: preset.barHeight
                )
                .padding(.top, 1)
            }

            if pacingMode == .arrowWithTime, let time = limit.timeRemainingText {
                Text(time)
                    .font(.system(size: detailSize))
                    .foregroundColor(.claudeBeige.opacity(0.45))
                    .lineLimit(1)
            }
        }
        // Every column is exactly the bar's width. Sizing to content instead
        // would let a long model name — the label comes from the API, so its
        // length is not ours to control — widen the row past the notch edge.
        .frame(width: preset.columnWidth, alignment: .leading)
    }
}

// MARK: - Notch content

struct ClaudeStatsView: View {
    @ObservedObject var manager: ClaudeUsageManager
    @ObservedObject var settings: ClaudeStatsSettings

    private var preset: ClaudeStatsSizePreset { settings.sizePreset }

    private var layout: ClaudeStatsLayout {
        ClaudeStatsLayout(usage: manager.usageData, settings: settings)
    }

    var body: some View {
        Group {
            if manager.isAuthenticated {
                content
            } else {
                signedOut
            }
        }
        .padding(.bottom, preset.bottomPadding)
        .opacity(manager.isLoading ? 0.75 : 1.0)
        .animation(.easeInOut(duration: 0.2), value: manager.isLoading)
        .animation(.easeInOut(duration: 0.35), value: manager.usageData)
    }

    private var content: some View {
        HStack(spacing: preset.statSpacing) {
            // Logo leads the row, then every stat column in reading order.
            Image("ClaudeLogo")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: preset.artworkSize, height: preset.artworkSize)

            ForEach(layout.limits) { limit in
                LimitColumn(
                    limit: limit,
                    preset: preset,
                    showBar: settings.showBars,
                    pacingMode: settings.pacingDisplayMode
                )
            }

            // Real credit spend. Absent entirely while it is zero.
            if let spend = layout.spend {
                Rectangle()
                    .fill(Color.claudeBeige.opacity(0.15))
                    .frame(width: ClaudeStatsLayout.dividerWidth, height: preset.artworkSize * 0.6)

                CreditsColumn(spend: spend, preset: preset, width: layout.creditsWidth)
            }

            if layout.isEmpty {
                Text("No usage data")
                    .font(.system(size: preset.titleFontSize))
                    .foregroundColor(.claudeBeige.opacity(0.5))
            }
        }
        // Keeps the first and last items clear of the curved edges.
        .padding(.horizontal, preset.edgeInset)
        // Any residual slack goes to the trailing edge so the logo stays pinned
        // to the leading one.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var signedOut: some View {
        HStack(spacing: 8) {
            Text("Claude")
                .font(.system(size: preset.titleFontSize, weight: .semibold, design: .rounded))
                .foregroundColor(.claudeCoral.opacity(0.6))

            Text("Open the menu to sign in")
                .font(.system(size: max(preset.titleFontSize - 1, 7), weight: .medium))
                .foregroundColor(.claudeBeige.opacity(0.5))
        }
        .padding(.horizontal, preset.edgeInset)
    }
}

/// Extra-usage credit spend.
///
/// Deliberately a step smaller than a stat column in every dimension — the
/// three limits are the point of the notch, this is supporting detail. `width`
/// is measured by `ClaudeStatsLayout` from these exact strings so the column
/// hugs its content and the trailing inset matches the logo's leading one.
struct CreditsColumn: View {
    let spend: CreditSpend
    let preset: ClaudeStatsSizePreset
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("CREDITS")
                .font(.system(size: preset.creditsLabelSize, weight: .semibold))
                .foregroundColor(.claudeBeige.opacity(0.45))
                .tracking(0.5)
                .lineLimit(1)

            Text(spend.usedText)
                .font(.system(size: preset.creditsValueSize, weight: .semibold, design: .rounded))
                .foregroundColor(.claudeBeige.opacity(0.8))
                .lineLimit(1)

            Text(spend.capText)
                .font(.system(size: preset.creditsDetailSize))
                .foregroundColor(.claudeBeige.opacity(0.35))
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }
}
