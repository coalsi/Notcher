//
//  CodexView.swift
//  Notcher
//
//  The Codex widget's content inside a notch: "Codex" sideways at the left,
//  then one column per limit, drawn exactly as Claude's are so the two read as
//  a pair.
//

import SwiftUI

struct CodexView: View {
    @ObservedObject var monitor: CodexMonitor
    @ObservedObject var settings: CodexSettings
    @ObservedObject var config: DisplayConfig

    private var size: NotchSize { config.size }

    var body: some View {
        // Countdowns and pacing move with the clock, and a window that passes
        // its reset starts again, so the widget redraws on the minute as well
        // as on each new record.
        TimelineView(.everyMinute) { timeline in
            let layout = CodexLayout(
                usage: monitor.usage, settings: settings, size: size, showTitle: config.showTitles, now: timeline.date
            )
            TitledWidget(
                title: layout.showTitle ? CodexLayout.title : nil,
                color: .notchSky.opacity(layout.isEmpty ? 0.6 : 1),
                size: size
            ) {
                if let message = layout.message {
                    Text(message)
                        .font(.system(size: max(size.titleFontSize - 1, 7), weight: .medium))
                        .foregroundColor(.notchBeige.opacity(0.5))
                        .lineLimit(2)
                        .frame(width: CodexLayout.placeholderWidth(size), height: layout.contentHeight, alignment: .leading)
                } else {
                    HStack(spacing: size.statSpacing) {
                        ForEach(layout.limits) { limit in
                            LimitColumn(
                                limit: limit,
                                size: size,
                                showBar: layout.showBars,
                                showResetTime: layout.showResetTime,
                                pacingMode: settings.pacingDisplayMode
                            )
                        }
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: monitor.usage)
    }
}
