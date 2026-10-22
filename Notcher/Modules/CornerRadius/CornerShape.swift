//
//  CornerShape.swift
//  Notcher
//
//  The filled wedge that rounds off a screen corner.
//
//  Built by subtracting a continuously rounded corner from a square, so the
//  curve is the same squircle macOS uses on windows rather than a circular arc.
//
//  Uses `Path.subtracting` rather than an even-odd fill of two overlaid paths:
//  the subtracting rectangle extends past this square, and even-odd would render
//  that overflow as filled instead of removing it.
//

import SwiftUI

struct CornerShape: Shape {
    let corner: ScreenCorner

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height)

        // Stands in for the screen content, extended far enough that only its
        // one rounded corner falls inside the wedge square.
        let overshoot = radius * 4
        let screenArea: CGRect
        let rounded: UnevenRoundedRectangle

        switch corner {
        case .topLeft:
            screenArea = CGRect(x: rect.minX, y: rect.minY, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: radius,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )

        case .topRight:
            screenArea = CGRect(x: rect.maxX - overshoot, y: rect.minY, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: radius,
                style: .continuous
            )

        case .bottomLeft:
            screenArea = CGRect(x: rect.minX, y: rect.maxY - overshoot, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: radius,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )

        case .bottomRight:
            screenArea = CGRect(x: rect.maxX - overshoot, y: rect.maxY - overshoot, width: overshoot, height: overshoot)
            rounded = UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: radius,
                topTrailingRadius: 0,
                style: .continuous
            )
        }

        // Confined to `rect` by construction.
        return Path(rect).subtracting(rounded.path(in: screenArea))
    }
}

struct CornerView: View {
    let corner: ScreenCorner
    let size: CGFloat

    var body: some View {
        CornerShape(corner: corner)
            .fill(Color.black)
            .frame(width: size, height: size)
    }
}
