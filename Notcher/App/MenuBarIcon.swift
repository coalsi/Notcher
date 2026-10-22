//
//  MenuBarIcon.swift
//  Notcher
//
//  The status-bar glyph: a small notch silhouette.
//

import AppKit

/// Draws the menu bar icon as a template image so macOS tints it correctly in
/// light, dark, and highlighted states.
func makeMenuBarIcon() -> NSImage {
    let width: CGFloat = 22
    let height: CGFloat = 14
    let ear: CGFloat = 3.5
    let radius: CGFloat = 5

    let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
        NSColor.black.setFill()

        // Left ear
        let left = NSBezierPath()
        left.move(to: NSPoint(x: ear, y: height))
        left.line(to: NSPoint(x: ear, y: height - ear))
        left.appendArc(
            withCenter: NSPoint(x: 0, y: height - ear),
            radius: ear,
            startAngle: 0,
            endAngle: 90,
            clockwise: false
        )
        left.close()
        left.fill()

        // Right ear
        let right = NSBezierPath()
        right.move(to: NSPoint(x: width - ear, y: height))
        right.line(to: NSPoint(x: width - ear, y: height - ear))
        right.appendArc(
            withCenter: NSPoint(x: width, y: height - ear),
            radius: ear,
            startAngle: 180,
            endAngle: 90,
            clockwise: true
        )
        right.close()
        right.fill()

        // Body, rounded at the bottom and squared off at the top.
        let bodyRect = NSRect(x: ear, y: 0, width: width - ear * 2, height: height)
        let body = NSBezierPath(roundedRect: bodyRect, xRadius: radius, yRadius: radius)
        body.append(NSBezierPath(rect: NSRect(
            x: ear,
            y: height - radius,
            width: width - ear * 2,
            height: radius
        )))
        body.fill()

        return true
    }

    image.isTemplate = true
    return image
}
