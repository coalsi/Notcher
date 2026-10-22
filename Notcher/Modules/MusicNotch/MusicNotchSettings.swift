//
//  MusicNotchSettings.swift
//  Notcher
//
//  Settings for the MusicNotch module.
//

import SwiftUI

enum MusicSizePreset: String, CaseIterable {
    case small, medium, large, extraLarge

    var displayName: String {
        switch self {
        case .small:      return "Small"
        case .medium:     return "Medium"
        case .large:      return "Large"
        case .extraLarge: return "Extra Large"
        }
    }

    var notchWidth: CGFloat {
        switch self {
        case .small: return 180
        case .medium: return 220
        case .large: return 280
        case .extraLarge: return 340
        }
    }

    var notchHeight: CGFloat {
        switch self {
        case .small: return 32
        case .medium: return 40
        case .large: return 48
        case .extraLarge: return 56
        }
    }

    var artworkSize: CGFloat {
        switch self {
        case .small: return 26
        case .medium: return 32
        case .large: return 40
        case .extraLarge: return 48
        }
    }

    var earSize: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 12
        case .large: return 14
        case .extraLarge: return 16
        }
    }

    var titleFontSize: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 12
        case .large: return 14
        case .extraLarge: return 16
        }
    }

    var artistFontSize: CGFloat {
        switch self {
        case .small: return 8
        case .medium: return 10
        case .large: return 12
        case .extraLarge: return 14
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .small: return 8
        case .medium: return 12
        case .large: return 16
        case .extraLarge: return 20
        }
    }

    var bottomPadding: CGFloat {
        switch self {
        case .small: return 4
        default: return 6
        }
    }

    var artworkCornerRadius: CGFloat {
        switch self {
        case .small: return 4
        case .medium: return 6
        case .large: return 8
        case .extraLarge: return 10
        }
    }
}

@MainActor
final class MusicNotchSettings: ObservableObject {
    private static let sizeKey = "notcher.musicnotch.sizePreset"
    private static let alignmentKey = "notcher.musicnotch.textAlignment"

    @Published var sizePreset: MusicSizePreset { didSet { persist() } }
    @Published var textAlignment: NotchTextAlignment { didSet { persist() } }

    init() {
        let size = UserDefaults.standard.string(forKey: Self.sizeKey) ?? ""
        sizePreset = MusicSizePreset(rawValue: size) ?? .medium

        let align = UserDefaults.standard.string(forKey: Self.alignmentKey) ?? ""
        textAlignment = NotchTextAlignment(rawValue: align) ?? .leading
    }

    private func persist() {
        UserDefaults.standard.set(sizePreset.rawValue, forKey: Self.sizeKey)
        UserDefaults.standard.set(textAlignment.rawValue, forKey: Self.alignmentKey)
    }
}
