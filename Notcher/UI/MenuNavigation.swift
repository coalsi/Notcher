//
//  MenuNavigation.swift
//  Notcher
//
//  Navigation state for the menu popover.
//
//  This lives outside the view hierarchy on purpose. Holding the current page
//  in `@State` meant it was discarded whenever the popover's hosting controller
//  was rebuilt, so the menu forgot where you were.
//

import SwiftUI

/// Which page the menu is showing.
enum MenuPage: Equatable {
    case root
    /// A module's settings, identified by module id.
    case module(String)
    /// App-level preferences.
    case app
}

@MainActor
final class MenuNavigation: ObservableObject {
    static let shared = MenuNavigation()

    @Published private(set) var page: MenuPage = .root

    private init() {}

    /// Slide forward to a page.
    func push(_ destination: MenuPage) {
        guard page != destination else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            page = destination
        }
    }

    /// Slide back to the module list.
    func popToRoot() {
        guard page != .root else { return }
        withAnimation(.easeInOut(duration: 0.22)) {
            page = .root
        }
    }

    /// Return to the list without animating. Called when the popover closes so
    /// the next open starts from a predictable place.
    func reset() {
        page = .root
    }
}
