//
//  Palette.swift
//  Notcher
//
//  The colours everything drawn on black shares — the notch's widgets and the
//  dock's info block — so they read as one design.
//

import SwiftUI

extension Color {
    /// Text, and at lower opacity labels and empty bar tracks.
    static let notchBeige = Color(red: 0.96, green: 0.93, blue: 0.88)
    /// Comfortable readings.
    static let notchTeal = Color(red: 0.45, green: 0.75, blue: 0.70)
    /// Readings running high.
    static let notchAmber = Color(red: 0.95, green: 0.70, blue: 0.35)
    /// Readings nearly full, and failures.
    static let notchAlert = Color(red: 0.90, green: 0.40, blue: 0.35)
    /// Claude's own colour, for its usage running ahead of pace.
    static let notchCoral = Color(red: 0.85, green: 0.47, blue: 0.34)
    /// Codex's title, to tell its columns from Claude's beside them.
    static let notchSky = Color(red: 0.55, green: 0.70, blue: 0.95)

    /// Teal while comfortable, amber when high, red when nearly full.
    static func severity(_ fraction: Double, high: Double, critical: Double) -> Color {
        fraction >= critical ? .notchAlert : fraction >= high ? .notchAmber : .notchTeal
    }
}
