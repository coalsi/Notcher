//
//  NotchShapes.swift
//  Notcher
//
//  Shape definitions for the notch silhouette.
//
//  Corners use SwiftUI's `.continuous` style — the squircle macOS draws on
//  windows — rather than circular arcs. The difference is not subtle at these
//  sizes: a circular arc changes curvature abruptly where it meets the straight
//  edge, so it reads as tighter and more pinched than a continuous corner of
//  the same radius. Matching Apple means matching the curve, not just the number.
//

import SwiftUI

/// The notch body: square at the top where it meets the bezel, continuously
/// rounded at the bottom.
struct NotchLiquidShape: Shape {
    var bottomCornerRadius: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        // Never let the radius exceed what the box can hold, or the corners
        // collapse into each other.
        let radius = min(bottomCornerRadius, min(rect.width / 2, rect.height))

        return UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius,
            topTrailingRadius: 0,
            style: .continuous
        )
        .path(in: rect)
    }
}

/// The concave wedge just outside each top corner, blending the notch into the
/// straight edge of the screen.
///
/// This curve is convex-inward — the inverse of a rounded corner — so it is
/// built by subtracting a continuously rounded corner from a square.
///
/// The subtraction uses `Path.subtracting`, a true boolean operation, rather
/// than overlaying the two paths and filling even-odd. The subtracting rectangle
/// deliberately extends past this square, and an even-odd fill renders that
/// overflow as filled — which painted a large black rectangle beside the notch.
struct NotchEarShape: Shape {
    var isLeftSide: Bool = true

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height)

        // The notch body's outer edge, extended well past the wedge so only its
        // rounded corner intersects this square.
        let overshoot = radius * 4
        let cutout: CGRect
        let rounded: UnevenRoundedRectangle

        if isLeftSide {
            // Wedge sits left of the notch; round its top-trailing corner.
            cutout = CGRect(x: rect.maxX - overshoot, y: rect.minY, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: radius,
                style: .continuous
            )
        } else {
            // Wedge sits right of the notch; round its top-leading corner.
            cutout = CGRect(x: rect.minX, y: rect.minY, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: radius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
        }

        // Confined to `rect` by construction, so nothing can spill outside the
        // ear's frame.
        return Path(rect).subtracting(rounded.path(in: cutout))
    }
}
