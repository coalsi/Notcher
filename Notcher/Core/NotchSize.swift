//
//  NotchSize.swift
//  Notcher
//
//  The four notch sizes, and every measurement that depends on which one a
//  display uses.
//

import CoreGraphics

enum NotchSize: String, CaseIterable {
    case small, medium, large, extraLarge

    var displayName: String {
        switch self {
        case .small:      return "Small"
        case .medium:     return "Medium"
        case .large:      return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    private func pick(_ s: CGFloat, _ m: CGFloat, _ l: CGFloat, _ xl: CGFloat) -> CGFloat {
        switch self {
        case .small: return s
        case .medium: return m
        case .large: return l
        case .extraLarge: return xl
        }
    }

    // MARK: Notch chrome

    /// The shortest a notch is drawn, however little its widgets need.
    var notchHeight: CGFloat { pick(44, 52, 60, 68) }
    /// Space between the notch's curved ends and its first and last widgets.
    var edgeInset: CGFloat { pick(16, 18, 20, 22) }
    /// Gap between neighbouring columns, and either side of a widget divider.
    var statSpacing: CGFloat { pick(6, 8, 10, 12) }
    var bottomPadding: CGFloat { pick(6, 8, 10, 12) }
    /// Breathing room shared above and below the tallest widget.
    var verticalSlack: CGFloat { pick(3, 4, 4, 5) }

    // MARK: Stat columns (shared by Claude and Local)

    var titleFontSize: CGFloat { pick(9, 10, 12, 14) }
    /// Width of one stat column, and of the bar inside it.
    var columnWidth: CGFloat { pick(54, 64, 76, 88) }
    var barHeight: CGFloat { pick(3, 3.5, 4, 4.5) }
    /// Album-art edge length, and the scale dividers are drawn at.
    var artworkSize: CGFloat { pick(26, 32, 40, 48) }

    // Every row of a stat column has a fixed height, so the height a widget
    // asks the notch for is arithmetic rather than a guess at how tall text
    // will turn out, and columns in neighbouring widgets line up row for row.
    var labelRowHeight: CGFloat { pick(10, 12, 14, 16) }
    var valueRowHeight: CGFloat { pick(17, 19, 21, 23) }
    var barRowHeight: CGFloat { pick(4.5, 5.5, 6, 7) }
    var detailRowHeight: CGFloat { pick(9.5, 11, 13, 15) }
    /// The optional last row: a second line of detail, or a job's buttons.
    var footerRowHeight: CGFloat { pick(13, 15, 17, 19) }

    /// Height of a stat column with the given optional rows.
    func statBlockHeight(bar: Bool, footer: Bool) -> CGFloat {
        labelRowHeight + valueRowHeight + (bar ? barRowHeight : 0)
            + detailRowHeight + (footer ? footerRowHeight : 0)
    }

    // MARK: Side titles

    // A widget's title runs sideways up its left edge. That costs one line of
    // text in width and nothing in height, which leaves the height for rows.
    var sideTitleFontSize: CGFloat { pick(8, 9, 10.5, 12) }
    var sideTitleWidth: CGFloat { pick(11, 12, 14, 16) }
    var sideTitleGap: CGFloat { pick(5, 6, 7, 8) }
    /// Width a titled widget needs on top of its columns.
    var sideTitleAllowance: CGFloat { sideTitleWidth + sideTitleGap }

    /// Width of the "using most" list in the Local widget.
    var appListWidth: CGFloat { pick(84, 94, 104, 120) }

    // Credits are supporting information, so each part is a step smaller than
    // its counterpart in a stat column.
    var creditsLabelSize: CGFloat { max(titleFontSize - 2, 6) }
    var creditsValueSize: CGFloat { titleFontSize + 1 }
    var creditsDetailSize: CGFloat { max(titleFontSize - 3, 5) }

    // MARK: Music

    /// Width of the track title and artist text beside the artwork.
    var musicTextWidth: CGFloat { pick(110, 132, 160, 190) }
    var musicTitleFontSize: CGFloat { pick(10, 12, 14, 16) }
    var musicArtistFontSize: CGFloat { pick(8, 10, 12, 14) }
    var artworkCornerRadius: CGFloat { pick(5, 7, 9, 11) }
}
