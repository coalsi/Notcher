//
//  DockShapes.swift
//  Notcher
//
//  The dock's silhouette: the notch turned upside down.
//
//  The body is square where it meets the bottom of the screen and rounded at
//  the top. Beside each bottom corner is an ear — the same concave curve the
//  notch has at the top — which flares the body into the screen edge, so the
//  dock looks like it grows out of the bezel rather than floating above it.
//
//  One shape rather than three views, so the silhouette stretches smoothly
//  while the dock's window animates to a new width.
//

import SwiftUI

struct DockSilhouette: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 4)
        guard r > 0 else { return Path(rect) }

        // Body: between the ears, full height, rounded at the top.
        var path = UnevenRoundedRectangle(
            topLeadingRadius: r, bottomLeadingRadius: 0,
            bottomTrailingRadius: 0, topTrailingRadius: r,
            style: .continuous
        ).path(in: CGRect(x: rect.minX + r, y: rect.minY, width: rect.width - r * 2, height: rect.height))

        // Ears: each a square at the foot of the body, cut by a rounded corner.
        path.addPath(CornerShape(corner: .bottomRight)
            .path(in: CGRect(x: rect.minX, y: rect.maxY - r, width: r, height: r)))
        path.addPath(CornerShape(corner: .bottomLeft)
            .path(in: CGRect(x: rect.maxX - r, y: rect.maxY - r, width: r, height: r)))
        return path
    }
}
