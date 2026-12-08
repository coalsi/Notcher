//
//  NotchShapes.swift
//  Notcher
//
//  The notch body. Its ears are `CornerShape`s.
//

import SwiftUI

/// Square at the top where it meets the bezel, continuously rounded at the
/// bottom.
struct NotchBodyShape: Shape {
    var bottomCornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        // Never let the radius exceed what the box can hold, or the corners
        // collapse into each other.
        let radius = min(bottomCornerRadius, rect.width / 2, rect.height)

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
