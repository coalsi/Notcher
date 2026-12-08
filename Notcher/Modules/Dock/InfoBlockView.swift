//
//  InfoBlockView.swift
//  Notcher
//
//  The info block at the end of the dock: what is playing, the time and date,
//  then CPU, memory, connection and network columns. Styled like the notch's
//  stat columns — small uppercase beige labels, bold rounded values, thin teal
//  bars — so the dock and the notch read as one design.
//
//  Each column is drawn into the rectangle `DockLayout` gave it, the same one
//  clicks are tested against.
//

import SwiftUI

/// Type sizes for each dock style.
private struct InfoType {
    let label: CGFloat
    let value: CGFloat
    let time: CGFloat
    let meridiem: CGFloat
    let date: CGFloat
    let rate: CGFloat
    let bar: CGFloat
    let rowSpacing: CGFloat
    /// Gap above the reading columns' label line.
    let readingInset: CGFloat

    init(_ style: DockStyle) {
        switch style {
        case .slim:
            label = 7.5; value = 13; time = 16; meridiem = 9; date = 9.5; rate = 9.5; bar = 3; rowSpacing = 1.5
            readingInset = 0
        case .full:
            label = 9; value = 18; time = 23; meridiem = 11.5; date = 11.5; rate = 11; bar = 4; rowSpacing = 3
            readingInset = 3
        }
    }
}

// MARK: - Block

struct InfoBlockView: View {
    let layout: DockLayout
    @ObservedObject var stats: DockStats
    @ObservedObject var nowPlaying: NowPlaying
    let pressed: InfoColumn?

    var body: some View {
        let type = InfoType(layout.metrics.style)

        ForEach(layout.info) { slot in
            // Readings hang from a shared top line so their labels line up;
            // the clock and Now Playing sit centred.
            let isReading = slot.column.isReading
            column(slot.column, type: type, width: slot.rect.width)
                .padding(.top, isReading ? type.readingInset : 0)
                .frame(width: slot.rect.width, height: slot.rect.height, alignment: isReading ? .topLeading : .leading)
                .opacity(pressed == slot.column ? 0.55 : 1)
                .animation(.easeOut(duration: 0.08), value: pressed)
                .position(x: slot.rect.midX, y: slot.rect.midY)
        }
    }

    @ViewBuilder
    private func column(_ column: InfoColumn, type: InfoType, width: CGFloat) -> some View {
        switch column {
        case .nowPlaying:
            NowPlayingColumn(nowPlaying: nowPlaying, type: type, artworkSize: layout.metrics.artworkSize)

        case .connection:
            ConnectionColumn(connection: stats.connection, type: type, width: width)

        case .clock:
            ClockColumn(type: type)

        case .cpu:
            StatColumn(
                symbol: "cpu", label: "CPU",
                value: Self.percent(stats.cpu),
                fraction: stats.cpu,
                color: .severity(stats.cpu, high: 0.8, critical: 0.95),
                type: type, width: width
            )

        case .memory:
            StatColumn(
                symbol: "memorychip", label: "MEM",
                value: Self.percent(stats.memory),
                fraction: stats.memory,
                color: .severity(stats.memory, high: 0.85, critical: 0.95),
                type: type, width: width
            )

        case .network:
            NetworkColumn(down: stats.downloadRate, up: stats.uploadRate, type: type)
        }
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }
}

// MARK: - Columns

/// Shared top row: a small symbol and an uppercase label.
private struct ColumnLabel: View {
    let symbol: String
    let text: String
    let type: InfoType

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: type.label, weight: .semibold))
            Text(text)
                .font(.system(size: type.label, weight: .semibold))
                .tracking(0.5)
        }
        .foregroundStyle(Color.notchBeige.opacity(0.55))
        .lineLimit(1)
    }
}

private struct ClockColumn: View {
    let type: InfoType

    /// Whether the user's region shows the time with AM/PM.
    private static let uses12Hour =
        (DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: type.rowSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(Self.time(context.date))
                        .font(.system(size: type.time, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.notchBeige)
                    if Self.uses12Hour {
                        Text(Self.meridiem(context.date))
                            .font(.system(size: type.meridiem, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.notchBeige.opacity(0.55))
                    }
                }
                Text(context.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: type.date, weight: .medium))
                    .foregroundStyle(Color.notchBeige.opacity(0.55))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }

    private static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = uses12Hour ? "h:mm" : "HH:mm"
        return formatter.string(from: date)
    }

    private static func meridiem(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "a"
        return formatter.string(from: date)
    }
}

private struct StatColumn: View {
    let symbol: String
    let label: String
    let value: String
    let fraction: Double
    let color: Color
    let type: InfoType
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: type.rowSpacing) {
            ColumnLabel(symbol: symbol, text: label, type: type)

            Text(value)
                .font(.system(size: type.value, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color == .notchTeal ? Color.notchBeige : color)
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.3), value: value)

            InfoBar(fraction: fraction, color: color, width: width, height: type.bar)
        }
    }
}

private struct NetworkColumn: View {
    let down: Double
    let up: Double
    let type: InfoType

    var body: some View {
        VStack(alignment: .leading, spacing: type.rowSpacing) {
            ColumnLabel(symbol: "arrow.up.arrow.down", text: "NET", type: type)
            rate("arrow.down", down, color: .notchTeal)
            rate("arrow.up", up, color: .notchAmber)
        }
    }

    private func rate(_ symbol: String, _ bytesPerSecond: Double, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: type.rate - 1.5, weight: .bold))
                .foregroundStyle(color)
            Text(DockStats.speedText(bytesPerSecond))
                .font(.system(size: type.rate, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.notchBeige.opacity(0.85))
        }
        .lineLimit(1)
    }
}

/// Album art, then the title over the artist. Paused shows dimmed art with a
/// pause glyph; clicking plays or pauses.
private struct NowPlayingColumn: View {
    @ObservedObject var nowPlaying: NowPlaying
    let type: InfoType
    let artworkSize: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if let artwork = nowPlaying.artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.notchBeige.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: artworkSize * 0.42, weight: .semibold))
                        .foregroundStyle(Color.notchBeige.opacity(0.55))
                }
            }
            .frame(width: artworkSize, height: artworkSize)
            .clipShape(RoundedRectangle(cornerRadius: artworkSize * 0.2, style: .continuous))
            .opacity(nowPlaying.isPlaying ? 1 : 0.45)
            .overlay {
                if !nowPlaying.isPlaying {
                    Image(systemName: "pause.fill")
                        .font(.system(size: artworkSize * 0.36, weight: .bold))
                        .foregroundStyle(Color.notchBeige)
                }
            }
            .animation(.easeOut(duration: 0.2), value: nowPlaying.isPlaying)

            VStack(alignment: .leading, spacing: type.rowSpacing) {
                Text(nowPlaying.title ?? "")
                    .font(.system(size: type.rate + 1.5, weight: .semibold))
                    .foregroundStyle(Color.notchBeige)
                Text(nowPlaying.artist ?? "")
                    .font(.system(size: type.date, weight: .medium))
                    .foregroundStyle(Color.notchBeige.opacity(0.55))
            }
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }
}

/// The connection in use: Wi-Fi with its network and signal, or Ethernet
/// with its link speed.
private struct ConnectionColumn: View {
    let connection: Connection
    let type: InfoType
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: type.rowSpacing) {
            switch connection {
            case .wifi(let name, let signal):
                ColumnLabel(symbol: "wifi", text: "WI-FI", type: type)
                value(name ?? "Connected")
                InfoBar(fraction: signal, color: signal < 0.3 ? .notchAmber : .notchTeal, width: width, height: type.bar)

            case .ethernet(let speed):
                ColumnLabel(symbol: "cable.connector.horizontal", text: "ETHERNET", type: type)
                value("Connected")
                detail(speed ?? "Wired")

            case .offline:
                ColumnLabel(symbol: "wifi.slash", text: "NETWORK", type: type)
                value("Offline")
                    .foregroundStyle(Color.notchAlert)
                detail("No connection")
            }
        }
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .font(.system(size: type.value - 2, weight: .bold, design: .rounded))
            .foregroundStyle(Color.notchBeige)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: type.label + 0.5, weight: .medium, design: .rounded))
            .foregroundStyle(Color.notchBeige.opacity(0.55))
            .lineLimit(1)
    }
}

/// The notch's usage bar, easing to each new reading.
private struct InfoBar: View {
    let fraction: Double
    let color: Color
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        UsageBar(percent: fraction * 100, color: color, width: width, height: height)
            .animation(.easeOut(duration: 0.4), value: fraction)
    }
}
