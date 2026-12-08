//
//  NotchStatColumn.swift
//  Notcher
//
//  The column every numeric notch widget is built from: heading, value, a fill
//  bar, a line of detail, and an optional last row for a second line or a pair
//  of buttons. Claude's limits and the Local widget both use it, so widgets
//  sharing a notch line up row for row and read as one design.
//

import SwiftUI

// MARK: - Bar

/// A thin capsule filled to `percent`.
struct UsageBar: View {
    let percent: Double
    let color: Color
    let width: CGFloat
    let height: CGFloat
    /// The empty part. The default suits the black of the notch and the dock.
    var track = Color.notchBeige.opacity(0.18)

    private var fraction: Double {
        min(max(percent / 100, 0), 1)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(track)

            Capsule()
                .fill(color)
                // A sliver of colour at very low percentages still reads as
                // "started", where a hairline would look like an empty bar.
                .frame(width: max(fraction * width, fraction > 0 ? 3 : 0))
        }
        .frame(width: width, height: height)
    }
}

// MARK: - Title

/// The name of a widget's source, running sideways up its left edge —
/// "Claude", "Local".
///
/// Every AI source is labelled the same way, with a word rather than a logo:
/// a cloud service has a logo to show, locally run models do not, and a row of
/// widgets where only some carry an emblem reads as uneven. Turned on its side
/// the word costs one line of width and no height, which leaves the notch's
/// height for rows of information.
struct NotchSideTitle: View {
    let text: String
    var color: Color = .notchBeige
    let size: NotchSize

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: size.sideTitleFontSize, weight: .heavy, design: .rounded))
            .tracking(size.sideTitleFontSize * 0.16)
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize()
            // Reads bottom to top, like the label on a chart's vertical axis.
            .rotationEffect(.degrees(-90))
            // Rotation does not change the space a view is given, so claim the
            // turned text's width explicitly: one line of text.
            .frame(width: size.sideTitleWidth)
    }
}

/// A widget's sideways title, then its content. A nil title leaves the content
/// alone, for displays with titles switched off.
struct TitledWidget<Content: View>: View {
    let title: String?
    var color: Color = .notchBeige
    let size: NotchSize
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .center, spacing: size.sideTitleGap) {
            if let title {
                NotchSideTitle(text: title, color: color, size: size)
            }
            content
        }
    }
}

// MARK: - Column

struct NotchStatColumn: View {
    let label: String
    let value: String
    var valueColor: Color = .notchBeige
    /// A small glyph after the value, e.g. a pacing arrow.
    var accessory: String?
    var accessoryColor: Color = .notchBeige
    /// 0...1. Nil leaves the bar empty.
    var barFraction: Double?
    var barColor: Color = .notchTeal
    /// False drops the bar's row altogether, for widgets with bars switched off.
    var hasBarRow = true
    var detail: String?
    var detailColor: Color = .notchBeige.opacity(0.45)
    /// A second line of detail in the last row.
    var footnote: String?
    var footnoteColor: Color = .notchBeige.opacity(0.45)
    /// Buttons for the last row, in place of `footnote`.
    var controls: AnyView?
    /// True keeps the last row even when this column has nothing to put in
    /// it, so every column in a widget is the same height.
    var hasFooterRow = false
    let size: NotchSize

    private var labelSize: CGFloat { max(size.titleFontSize - 1, 7) }
    private var valueSize: CGFloat { size.titleFontSize + 5 }
    private var detailSize: CGFloat { max(size.titleFontSize - 2, 6) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased())
                .font(.system(size: labelSize, weight: .semibold))
                .foregroundColor(.notchBeige.opacity(0.55))
                .tracking(0.5)
                .lineLimit(1)
                .frame(height: size.labelRowHeight)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: valueSize, weight: .bold, design: .rounded))
                    .foregroundColor(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())

                if let accessory {
                    Text(accessory)
                        .font(.system(size: valueSize - 3, weight: .semibold))
                        .foregroundColor(accessoryColor)
                }
            }
            .frame(height: size.valueRowHeight)

            if hasBarRow {
                Group {
                    if let barFraction {
                        UsageBar(
                            percent: barFraction * 100,
                            color: barColor,
                            width: size.columnWidth,
                            height: size.barHeight
                        )
                    } else {
                        Color.clear
                    }
                }
                .frame(height: size.barRowHeight)
            }

            Text(detail ?? " ")
                .font(.system(size: detailSize))
                .foregroundColor(detailColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: size.detailRowHeight)

            if hasFooterRow {
                Group {
                    if let controls {
                        controls
                    } else {
                        Text(footnote ?? " ")
                            .font(.system(size: detailSize))
                            .foregroundColor(footnoteColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(height: size.footerRowHeight)
            }
        }
        // Every column is exactly one column wide. Sizing to content instead
        // would let a long label — some come from an API or a process name, so
        // their length is not ours to control — widen the row past its slot.
        .frame(width: size.columnWidth, alignment: .leading)
    }
}
