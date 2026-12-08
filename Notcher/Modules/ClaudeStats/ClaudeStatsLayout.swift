//
//  ClaudeStatsLayout.swift
//  Notcher
//
//  Decides what the Claude widget shows and how much room it needs. The view
//  and the notch host both read this one type rather than each re-deriving the
//  answer, so the space reserved always matches what is drawn.
//

import SwiftUI
import AppKit

@MainActor
struct ClaudeStatsLayout {
    let size: NotchSize
    /// Limits to draw, in reading order.
    let limits: [UsageLimit]
    /// Credit spend, present only when there is some to show.
    let spend: CreditSpend?
    /// Whether the sideways title is drawn.
    let showTitle: Bool
    let showBars: Bool
    let showResetTime: Bool

    init(usage: ClaudeUsageData, settings: ClaudeStatsSettings, size: NotchSize, showTitle: Bool) {
        self.size = size
        self.showTitle = showTitle
        showBars = settings.showBars
        showResetTime = settings.showResetTime

        var visible: [UsageLimit] = []
        if settings.showSession, let session = usage.session {
            visible.append(session)
        }
        if settings.showWeekly, let weekly = usage.weekly {
            visible.append(weekly)
        }
        if settings.showModelLimit, let model = usage.modelLimits.first {
            visible.append(model)
        }
        limits = visible

        // Real money is worth the space; $0 is not.
        spend = usage.spend.flatMap { $0.hasSpend ? $0 : nil }
    }

    /// Runs sideways up the widget's left edge.
    static let title = "Claude"

    /// Height of the widget's columns.
    var contentHeight: CGFloat { size.statBlockHeight(bar: showBars, footer: showResetTime) }

    private var titleWidth: CGFloat { showTitle ? size.sideTitleAllowance : 0 }

    var showsCredits: Bool { spend != nil }

    /// Width the credits column needs, measured from the strings it will
    /// actually draw.
    ///
    /// A fixed width sized like a stat column left slack to the right of the
    /// short credit text, which read as a much larger gap on that side than the
    /// logo has on the other. Measuring makes the trailing edge inset the only
    /// space after it, so both ends match.
    var creditsWidth: CGFloat {
        guard let spend else { return 0 }

        let heading = Self.textWidth("CREDITS", size: size.creditsLabelSize, weight: .semibold)
            + Self.headingTracking * 7
        let amount = Self.textWidth(spend.usedText, size: size.creditsValueSize, weight: .bold)
        let detail = Self.textWidth(spend.capText, size: size.creditsDetailSize, weight: .regular)

        // Rounded-design digits run a little wider than the system face used to
        // measure, so allow a couple of points rather than risk truncation.
        return ceil(max(heading, max(amount, detail))) + 2
    }

    private static let headingTracking: CGFloat = 0.5

    private static func textWidth(_ string: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return (string as NSString).size(withAttributes: [.font: font]).width
    }

    var isEmpty: Bool { limits.isEmpty && spend == nil }

    /// Width the widget needs, excluding the notch's own edge insets.
    ///
    /// Counted the same way the view lays it out: one fixed-width column per
    /// limit, then an optional divider and credits column, with `statSpacing`
    /// between every pair, after the sideways title.
    var contentWidth: CGFloat {
        guard !isEmpty else { return Self.placeholderWidth(size) + titleWidth }

        var items = limits.count
        var width = CGFloat(limits.count) * size.columnWidth

        if showsCredits {
            items += limits.isEmpty ? 1 : 2       // credits column, plus a divider when it follows limits
            width += creditsWidth + (limits.isEmpty ? 0 : Self.dividerWidth)
        }

        return width + size.statSpacing * CGFloat(max(items - 1, 0)) + titleWidth
    }

    /// Room for a short message beside the title, used while signed out or
    /// before the first usage data arrives.
    static func placeholderWidth(_ size: NotchSize) -> CGFloat {
        size.columnWidth * 1.6
    }

    static let dividerWidth: CGFloat = 1
}
