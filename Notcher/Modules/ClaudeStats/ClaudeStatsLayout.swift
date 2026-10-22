//
//  ClaudeStatsLayout.swift
//  Notcher
//
//  Decides what the Claude notch shows and how wide it needs to be.
//
//  The view and the window controller must agree exactly: if the window is
//  narrower than what the view draws, the content is clipped. Both read this
//  one type rather than each re-deriving the answer, so they cannot drift.
//

import SwiftUI
import AppKit

@MainActor
struct ClaudeStatsLayout {
    let preset: ClaudeStatsSizePreset
    /// Limits to draw, in reading order.
    let limits: [UsageLimit]
    /// Credit spend, present only when there is some to show.
    let spend: CreditSpend?

    init(usage: ClaudeUsageData, settings: ClaudeStatsSettings) {
        preset = settings.sizePreset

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

        let heading = Self.textWidth("CREDITS", size: preset.creditsLabelSize, weight: .semibold)
            + Self.headingTracking * 7
        let amount = Self.textWidth(spend.usedText, size: preset.creditsValueSize, weight: .bold)
        let detail = Self.textWidth(spend.capText, size: preset.creditsDetailSize, weight: .regular)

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

    /// Width the notch body needs to draw this content without clipping.
    ///
    /// Counted the same way the view lays it out: logo, one fixed-width column
    /// per limit, then an optional divider and credits column, with `statSpacing`
    /// between every pair and `edgeInset` at each end.
    var requiredWidth: CGFloat {
        var columns = 1 + limits.count            // logo + one per limit
        var width = preset.artworkSize + CGFloat(limits.count) * preset.columnWidth

        if showsCredits {
            columns += 2                          // divider + credits column
            width += Self.dividerWidth + creditsWidth
        }

        width += preset.statSpacing * CGFloat(max(columns - 1, 0))
        width += preset.edgeInset * 2
        return width
    }

    static let dividerWidth: CGFloat = 1
}
