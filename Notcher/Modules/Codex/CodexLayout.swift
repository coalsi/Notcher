//
//  CodexLayout.swift
//  Notcher
//
//  Decides what the Codex widget shows and how much room it needs. The view
//  and the notch host both read this one type, so the space reserved always
//  matches what is drawn.
//

import SwiftUI

@MainActor
struct CodexLayout {
    /// Runs sideways up the widget's left edge.
    static let title = "Codex"

    let size: NotchSize
    /// Limits to draw, in reading order.
    let limits: [UsageLimit]
    /// What to say in place of the limits when there are none to draw.
    let message: String?
    let showTitle: Bool
    let showBars: Bool
    let showResetTime: Bool

    init(
        usage: CodexUsage, showSession: Bool, showWeekly: Bool, showBars: Bool, showResetTime: Bool,
        size: NotchSize, showTitle: Bool, now: Date = Date()
    ) {
        self.size = size
        self.showTitle = showTitle
        self.showBars = showBars
        self.showResetTime = showResetTime

        limits = (usage.reading?.limits(now: now) ?? []).filter { limit in
            switch limit.kind {
            case .session: return showSession
            case .weekly:  return showWeekly
            default:       return true
            }
        }
        if limits.isEmpty {
            message = usage == .missing ? "Codex has not\nrun on this Mac" : "No usage data"
        } else {
            message = nil
        }
    }

    init(usage: CodexUsage, settings: CodexSettings, size: NotchSize, showTitle: Bool, now: Date = Date()) {
        self.init(
            usage: usage,
            showSession: settings.showSession, showWeekly: settings.showWeekly,
            showBars: settings.showBars, showResetTime: settings.showResetTime,
            size: size, showTitle: showTitle, now: now
        )
    }

    var isEmpty: Bool { limits.isEmpty }

    /// Height of the widget's columns.
    var contentHeight: CGFloat { size.statBlockHeight(bar: showBars, footer: showResetTime) }

    /// Width the widget needs, excluding the notch's own edge insets: one
    /// column per limit with `statSpacing` between them, after the sideways title.
    var contentWidth: CGFloat {
        let title = showTitle ? size.sideTitleAllowance : 0
        guard !isEmpty else { return Self.placeholderWidth(size) + title }
        return CGFloat(limits.count) * size.columnWidth + size.statSpacing * CGFloat(limits.count - 1) + title
    }

    /// Room for a short message beside the title.
    static func placeholderWidth(_ size: NotchSize) -> CGFloat {
        size.columnWidth * 1.6
    }
}
