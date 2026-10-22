//
//  LaunchAtLogin.swift
//  Notcher
//
//  Wrapper around SMAppService for the "Open at Login" toggle.
//

import ServiceManagement

@MainActor
enum LaunchAtLogin {
    /// Whether macOS is currently set to launch Notcher at login.
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// True when the user has explicitly disabled the item in System Settings.
    /// macOS will not let the app re-register in that state, so the UI needs to
    /// point the user at System Settings rather than silently failing.
    static var requiresUserApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Register or unregister the login item.
    /// - Returns: `true` if the change took effect.
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            Log.shared.log(.info, "Launch at login \(enabled ? "enabled" : "disabled")")
            return true
        } catch {
            Log.shared.log(.warn, "Launch at login change failed: \(error.localizedDescription)")
            return false
        }
    }
}
