//
//  CornerRadiusSettings.swift
//  Notcher
//
//  Settings for the CornerRadius module.
//
//  Keys are unprefixed and match the previous app's, so migrated values load
//  straight through.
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

enum ScreenCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .topLeft:     return "TL"
        case .topRight:    return "TR"
        case .bottomLeft:  return "BL"
        case .bottomRight: return "BR"
        }
    }

    var displayName: String {
        switch self {
        case .topLeft:     return "Top Left"
        case .topRight:    return "Top Right"
        case .bottomLeft:  return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }

    var defaultsKey: String {
        switch self {
        case .topLeft:     return "CornerRadiusTopLeftEnabled"
        case .topRight:    return "CornerRadiusTopRightEnabled"
        case .bottomLeft:  return "CornerRadiusBottomLeftEnabled"
        case .bottomRight: return "CornerRadiusBottomRightEnabled"
        }
    }
}

@MainActor
final class CornerRadiusSettings: ObservableObject {
    static let shared = CornerRadiusSettings()

    private static let sizePresetKey = "CornerRadiusSizePreset"
    private static let customSizeKey = "CornerRadiusCustomSize"
    private static let disabledDisplaysKey = "CornerRadiusDisabledDisplays"
    private static let systemDefaultAppliedKey = "notcher.cornerRadius.systemDefaultApplied"

    @Published var sizePreset: RadiusSize {
        didSet { UserDefaults.standard.set(sizePreset.rawValue, forKey: Self.sizePresetKey) }
    }

    @Published var customSize: CGFloat {
        didSet { UserDefaults.standard.set(Double(customSize), forKey: Self.customSizeKey) }
    }

    @Published var enabledCorners: Set<ScreenCorner> {
        didSet {
            for corner in ScreenCorner.allCases {
                UserDefaults.standard.set(enabledCorners.contains(corner), forKey: corner.defaultsKey)
            }
        }
    }

    @Published var disabledDisplays: Set<CGDirectDisplayID> {
        didSet {
            UserDefaults.standard.set(
                disabledDisplays.map { Int($0) },
                forKey: Self.disabledDisplaysKey
            )
        }
    }

    /// Radius actually in effect.
    var currentSize: CGFloat {
        sizePreset == .custom ? customSize : sizePreset.pixelValue
    }

    private init() {
        let defaults = UserDefaults.standard

        sizePreset = RadiusSize(rawValue: defaults.string(forKey: Self.sizePresetKey) ?? "") ?? .system

        // One-time move to the system-matched radius for installs that predate
        // it, including settings carried over from Notcher. Applied once, so a
        // later deliberate choice of another size is not overridden.
        if !defaults.bool(forKey: Self.systemDefaultAppliedKey) {
            sizePreset = .system
            defaults.set(RadiusSize.system.rawValue, forKey: Self.sizePresetKey)
            defaults.set(true, forKey: Self.systemDefaultAppliedKey)
        }

        let saved = defaults.double(forKey: Self.customSizeKey)
        customSize = saved > 0 ? CGFloat(saved) : 20

        // Corners default to on when never configured.
        var corners = Set<ScreenCorner>()
        for corner in ScreenCorner.allCases {
            if defaults.object(forKey: corner.defaultsKey) as? Bool ?? true {
                corners.insert(corner)
            }
        }
        enabledCorners = corners

        let ids = defaults.array(forKey: Self.disabledDisplaysKey) as? [Int] ?? []
        disabledDisplays = Set(ids.map { CGDirectDisplayID($0) })
    }

    func isDisplayEnabled(_ id: CGDirectDisplayID) -> Bool {
        !disabledDisplays.contains(id)
    }

    func setDisplay(_ id: CGDirectDisplayID, enabled: Bool) {
        if enabled {
            disabledDisplays.remove(id)
        } else {
            disabledDisplays.insert(id)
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
