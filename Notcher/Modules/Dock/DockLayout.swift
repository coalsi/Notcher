//
//  DockLayout.swift
//  Notcher
//
//  Where everything in the dock goes, computed once and used for both drawing
//  and clicking, so what you see and what you hit can never disagree.
//
//  Coordinates are the dock window's, origin at the top left. The window is the
//  dock body plus one "ear" on each side — the concave curves that blend the
//  body into the bottom edge of the screen, like the notch flipped over.
//

import CoreGraphics

enum DockStyle: String, CaseIterable, Sendable {
    /// Whole icons, running indicator underneath.
    case full
    /// A shorter dock: icons sink into the bottom edge of the screen so only
    /// their tops show, and the running indicator sits above them.
    case slim

    var title: String {
        switch self {
        case .full: return "Full"
        case .slim: return "Slim"
        }
    }
}

struct DockMetrics: Equatable, Sendable {
    var style: DockStyle
    var iconSize: CGFloat
    /// Space between neighbouring icons.
    var itemGap: CGFloat = 8
    /// Space either side of a section divider.
    var dividerSpacing: CGFloat = 12
    /// The notch's corner radius: the body's top corners and the ears share it.
    var cornerRadius: CGFloat = DisplayConfig.cornerRadius
    var indicatorHeight: CGFloat = 4

    // Full style.
    private static let fullTopPadding: CGFloat = 11
    /// Room under the icons for the running indicator.
    private static let fullBottomPadding: CGFloat = 15
    private static let fullIndicatorGap: CGFloat = 5

    // Slim style.
    private static let slimIndicatorTop: CGFloat = 5
    private static let slimIconTop: CGFloat = 14
    /// How much of each icon shows above the bottom of the screen.
    private static let slimVisibleFraction: CGFloat = 0.55

    /// Space between the body's sides and the first and last icon.
    var edgeInset: CGFloat { style == .slim ? 14 : 18 }

    /// Where the top of each icon sits.
    var iconTop: CGFloat { style == .slim ? Self.slimIconTop : Self.fullTopPadding }

    var height: CGFloat {
        switch style {
        case .full: return Self.fullTopPadding + iconSize + Self.fullBottomPadding
        case .slim: return Self.slimIconTop + (iconSize * Self.slimVisibleFraction).rounded()
        }
    }

    /// Where the top of the running indicator sits: under the icon in Full,
    /// over it in Slim.
    var indicatorTop: CGFloat {
        style == .slim ? Self.slimIndicatorTop : iconTop + iconSize + Self.fullIndicatorGap
    }

    /// Full grows the icon a little on hover. Slim raises it out of the dock
    /// instead (see `RaisedIcon`), so it doesn't scale.
    var hoverScale: CGFloat { style == .slim ? 1 : 1.1 }

    /// Slim hover: how far above the bottom of the screen a raised icon's
    /// bottom edge sits. The whole icon shows, and its top reaches
    /// `raisedOverhang` past the top of the dock.
    var raisedBottomInset: CGFloat { 6 }
    var raisedOverhang: CGFloat { raisedBottomInset + iconSize - height }

    var dividerTop: CGFloat { iconTop + iconSize * 0.15 }
    /// In Slim the divider runs into the screen edge, like the icons.
    var dividerHeight: CGFloat { style == .slim ? height - dividerTop : iconSize * 0.7 }

    /// Capped so the top corners and the ears never collide on a short dock.
    var radius: CGFloat { min(cornerRadius, height / 2) }

    // MARK: Info block

    /// Each column has a fixed width, sized for its longest value ("12:59 PM",
    /// "100%", "999 KB/s"), so the dock never changes width as values change.
    func infoWidth(_ column: InfoColumn) -> CGFloat {
        let slim = style == .slim
        switch column {
        case .nowPlaying: return slim ? 150 : 196
        case .clock: return slim ? 66 : 86
        case .cpu, .memory: return slim ? 46 : 56
        case .connection: return slim ? 76 : 94
        case .network: return slim ? 64 : 76
        }
    }

    /// Album art edge in the Now Playing column: as tall as the block's rows.
    var artworkSize: CGFloat { style == .slim ? 30 : 46 }

    var infoGap: CGFloat { style == .slim ? 12 : 16 }
    /// The block's rows sit between these, clear of Slim's indicator line.
    var infoTop: CGFloat { style == .slim ? 6 : 12 }
    var infoHeight: CGFloat { height - infoTop - (style == .slim ? 4 : 12) }
}

/// The columns of the info block at the end of the dock, left to right.
enum InfoColumn: String, CaseIterable, Sendable {
    case nowPlaying, clock, cpu, memory, connection, network

    var title: String {
        switch self {
        case .nowPlaying: return "Now playing"
        case .clock:      return "Clock"
        case .cpu:        return "CPU"
        case .memory:     return "Memory"
        case .connection: return "Wi-Fi or Ethernet"
        case .network:    return "Network speed"
        }
    }

    /// Whether the column shows a reading taken by `DockStats`.
    var isReading: Bool {
        switch self {
        case .cpu, .memory, .connection, .network: return true
        case .nowPlaying, .clock: return false
        }
    }
}

struct DockLayout: Equatable, Sendable {
    struct Slot: Equatable, Identifiable, Sendable {
        let item: DockItem
        /// The icon's square.
        let rect: CGRect
        var id: String { item.id }
    }

    struct InfoSlot: Equatable, Identifiable, Sendable {
        let column: InfoColumn
        let rect: CGRect
        var id: InfoColumn { column }
    }

    let metrics: DockMetrics
    let slots: [Slot]
    /// Horizontal centres of the section dividers.
    let dividers: [CGFloat]
    /// The info block's columns, after the last divider; empty when it's off.
    let info: [InfoSlot]
    let bodyRect: CGRect
    let windowSize: CGSize

    /// Lays out `sections` left to right with a divider between each, then the
    /// info block's `infoColumns` (none when it's off).
    init(sections: [[DockItem]], infoColumns: [InfoColumn] = [], metrics m: DockMetrics) {
        let ear = m.radius
        var x = ear + m.edgeInset
        var slots: [Slot] = []
        var dividers: [CGFloat] = []

        for (index, section) in sections.enumerated() where !section.isEmpty {
            if index > 0 && !slots.isEmpty {
                x += m.dividerSpacing
                dividers.append(x + 0.5)
                x += 1 + m.dividerSpacing
            }
            for (position, item) in section.enumerated() {
                if position > 0 { x += m.itemGap }
                slots.append(Slot(item: item, rect: CGRect(x: x, y: m.iconTop, width: m.iconSize, height: m.iconSize)))
                x += m.iconSize
            }
        }

        var info: [InfoSlot] = []
        if !infoColumns.isEmpty {
            if !slots.isEmpty {
                x += m.dividerSpacing
                dividers.append(x + 0.5)
                x += 1 + m.dividerSpacing
            }
            for (index, column) in infoColumns.enumerated() {
                if index > 0 { x += m.infoGap }
                let width = m.infoWidth(column)
                info.append(InfoSlot(column: column, rect: CGRect(x: x, y: m.infoTop, width: width, height: m.infoHeight)))
                x += width
            }
        }

        let bodyWidth = x + m.edgeInset - ear
        self.metrics = m
        self.slots = slots
        self.info = info
        self.dividers = dividers
        self.bodyRect = CGRect(x: ear, y: 0, width: bodyWidth, height: m.height)
        self.windowSize = CGSize(width: bodyWidth + ear * 2, height: m.height)
    }

    /// The item under `point`. Each icon's target reaches halfway to its
    /// neighbours and the full height of the body, so there are no dead spots
    /// between icons.
    func item(at point: CGPoint) -> DockItem? {
        guard bodyRect.contains(point) else { return nil }
        let reach = metrics.itemGap / 2
        for slot in slots where slot.item.kind != .placeholder {
            if point.x >= slot.rect.minX - reach && point.x < slot.rect.maxX + reach {
                return slot.item
            }
        }
        return nil
    }

    func slot(for id: String) -> Slot? {
        slots.first { $0.item.id == id }
    }

    /// The info column under `point`, reaching halfway into the gaps.
    func infoColumn(at point: CGPoint) -> InfoColumn? {
        guard bodyRect.contains(point) else { return nil }
        let reach = metrics.infoGap / 2
        return info.first { point.x >= $0.rect.minX - reach && point.x < $0.rect.maxX + reach }?.column
    }
}
