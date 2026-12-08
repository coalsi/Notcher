//
//  CornerShape.swift
//  Notcher
//
//  The one concave curve everything in Notcher is drawn with: a square with a
//  continuously rounded corner cut out of it.
//
//  It rounds off a screen corner, it is the "ear" that blends a notch into the
//  top edge of the screen, and it is the ear that blends the dock into the
//  bottom edge. The curve is the squircle macOS draws on windows rather than a
//  circular arc — an arc changes curvature abruptly where it meets the straight
//  edge, so it reads as tighter and more pinched at the same radius.
//
//  The cut uses `Path.subtracting`, a true boolean operation, rather than
//  overlaying the two paths and filling even-odd: the cutting rectangle extends
//  past the square, and an even-odd fill paints that overflow instead of
//  removing it.
//

import SwiftUI

/// A corner of a rectangle, named as on a screen.
enum ScreenCorner: String, CaseIterable, Identifiable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    var id: String { rawValue }
}

/// The wedge left when the corner at `corner` is rounded off: everything in
/// the square that lies outside the curve.
struct CornerShape: Shape {
    let corner: ScreenCorner

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height)
        guard radius > 0 else { return Path() }

        // The rounded area, extended far enough that only its one rounded
        // corner falls inside the square.
        let overshoot = radius * 4
        let cutter: CGRect
        var radii = RectangleCornerRadii()

        switch corner {
        case .topLeft:
            cutter = CGRect(x: rect.minX, y: rect.minY, width: overshoot, height: overshoot)
            radii.topLeading = radius
        case .topRight:
            cutter = CGRect(x: rect.maxX - overshoot, y: rect.minY, width: overshoot, height: overshoot)
            radii.topTrailing = radius
        case .bottomLeft:
            cutter = CGRect(x: rect.minX, y: rect.maxY - overshoot, width: overshoot, height: overshoot)
            radii.bottomLeading = radius
        case .bottomRight:
            cutter = CGRect(x: rect.maxX - overshoot, y: rect.maxY - overshoot, width: overshoot, height: overshoot)
            radii.bottomTrailing = radius
        }

        // Confined to `rect` by construction, so nothing spills outside it.
        return Path(rect).subtracting(
            UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: cutter)
        )
    }
}
