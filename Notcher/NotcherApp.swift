//
//  NotcherApp.swift
//  Notcher
//
//  Entry point. Notcher is a menu bar agent (LSUIElement), so it defines no
//  scenes — all UI is created by the delegate.
//

import SwiftUI

@main
struct NotcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}
