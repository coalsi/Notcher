//
//  CornerRadiusSettings.swift
//  Notcher
//
//  Corner rounding settings for one display.
//

import SwiftUI
import Combine

enum RadiusSize: String, CaseIterable {
    /// Follows the OS window corner radius, so screen corners match the windows
    /// drawn on top of them. The default.
    case system
    case small, medium, large, custom

    @MainActor
    var displayName: String {
        switch self {
        case .system: return "Match macOS (\(Int(SystemAppearance.windowCornerRadius))px)"
        case .small:  return "Small (12px)"
        case .medium: return "Medium (20px)"
        case .large:  return "Large (30px)"
        case .custom: return "Custom…"
        }
    }

    @MainActor
    var pixelValue: CGFloat {
        switch self {
        case .system: return SystemAppearance.windowCornerRadius
        case .small:  return 12
        case .medium: return 20
        case .large:  return 30
        case .custom: return 20
        }
    }
}

extension ScreenCorner {
    var displayName: String {
        switch self {
        case .topLeft:     return "Top Left"
        case .topRight:    return "Top Right"
        case .bottomLeft:  return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }

    /// Where this corner's switch was stored when corners were one global
    /// setting. Read as the starting value for a display never configured.
    var legacyDefaultsKey: String {
        switch self {
        case .topLeft:     return "CornerRadiusTopLeftEnabled"
        case .topRight:    return "CornerRadiusTopRightEnabled"
        case .bottomLeft:  return "CornerRadiusBottomLeftEnabled"
        case .bottomRight: return "CornerRadiusBottomRightEnabled"
        }
    }
}

/// Corner rounding for one display.
///
/// A display that has never been configured starts from the values the app
/// used when these were a single global setting, so an upgrade changes nothing.
@MainActor
final class CornerRadiusSettings: ObservableObject {
    static let scope = "cornerradius"

    private static let legacySizePresetKey = "CornerRadiusSizePreset"
    private static let legacyCustomSizeKey = "CornerRadiusCustomSize"

    private let defaults: DisplayDefaults

    @Published var sizePreset: RadiusSize {
        didSet { defaults.set(sizePreset.rawValue, "sizePreset") }
    }

    @Published var customSize: CGFloat {
        didSet { defaults.set(Int(customSize), "customSize") }
    }

    @Published var enabledCorners: Set<ScreenCorner> {
        didSet { defaults.set(enabledCorners.map(\.rawValue).sorted(), "corners") }
    }

    /// Radius actually in effect.
    var currentSize: CGFloat {
        sizePreset == .custom ? customSize : sizePreset.pixelValue
    }

    init(display: String) {
        defaults = DisplayDefaults(display: display, scope: Self.scope)
        let legacy = UserDefaults.standard

        let preset = defaults.string("sizePreset") ?? legacy.string(forKey: Self.legacySizePresetKey) ?? ""
        sizePreset = RadiusSize(rawValue: preset) ?? .system

        let legacyCustom = legacy.double(forKey: Self.legacyCustomSizeKey)
        customSize = CGFloat(defaults.integer("customSize") ?? (legacyCustom > 0 ? Int(legacyCustom) : 20))

        if let saved = defaults.strings("corners") {
            enabledCorners = Set(saved.compactMap(ScreenCorner.init(rawValue:)))
        } else {
            // Corners default to on when never configured.
            enabledCorners = Set(ScreenCorner.allCases.filter {
                legacy.object(forKey: $0.legacyDefaultsKey) as? Bool ?? true
            })
        }
    }

    func setCorner(_ corner: ScreenCorner, enabled: Bool) {
        if enabled {
            enabledCorners.insert(corner)
        } else {
            enabledCorners.remove(corner)
        }
    }
}
