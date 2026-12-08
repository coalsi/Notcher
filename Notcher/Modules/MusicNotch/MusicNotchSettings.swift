//
//  MusicNotchSettings.swift
//  Notcher
//
//  Settings for the Music widget on one display.
//

import SwiftUI

enum NotchTextAlignment: String, CaseIterable {
    case leading, center, trailing

    var displayName: String {
        switch self {
        case .leading:  return "Left"
        case .center:   return "Center"
        case .trailing: return "Right"
        }
    }

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        }
    }

    var alignment: Alignment {
        switch self {
        case .leading:  return .leading
        case .center:   return .center
        case .trailing: return .trailing
        }
    }
}

@MainActor
final class MusicNotchSettings: ObservableObject {
    static let scope = "musicnotch"

    private let defaults: DisplayDefaults

    @Published var textAlignment: NotchTextAlignment {
        didSet { defaults.set(textAlignment.rawValue, "textAlignment") }
    }

    init(display: String) {
        defaults = DisplayDefaults(display: display, scope: Self.scope)
        textAlignment = defaults.string("textAlignment").flatMap(NotchTextAlignment.init(rawValue:)) ?? .leading
    }
}
