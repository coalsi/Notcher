//
//  SystemAppearance.swift
//  Notcher
//
//  System-matched geometry, so Notcher's shapes agree with the OS rather than
//  using hand-picked numbers.
//

import AppKit
import ObjectiveC.runtime

@MainActor
enum SystemAppearance {
    /// macOS 26's window corner radius, used if the live value cannot be read.
    /// Measured from `NSWindow._effectiveCornerRadius` on macOS 26.5.
    private static let fallbackWindowCornerRadius: CGFloat = 16

    private static var cachedWindowCornerRadius: CGFloat?

    /// The corner radius macOS currently uses for standard windows.
    ///
    /// Every rounded corner Notcher draws derives from this, so the notch and
    /// the screen-corner overlays match the windows sitting next to them.
    static var windowCornerRadius: CGFloat {
        if let cachedWindowCornerRadius { return cachedWindowCornerRadius }
        let value = measuredWindowCornerRadius() ?? fallbackWindowCornerRadius
        cachedWindowCornerRadius = value
        Log.shared.log(.info, "System window corner radius: \(value)pt")
        return value
    }

    /// Read the radius from a throwaway off-screen window.
    ///
    /// AppKit exposes no public API for this, so it goes through a private
    /// getter — guarded by `responds(to:)` and backed by a fallback, so a
    /// future macOS that renames or removes it degrades to the constant above
    /// rather than breaking. Measured once and cached.
    private static func measuredWindowCornerRadius() -> CGFloat? {
        let probe = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        // Required under ARC. NSWindow defaults this to true for windows created
        // in code, so closing one releases it while ARC releases it again — an
        // over-release that crashes when the autorelease pool drains. The window
        // is never shown, so letting ARC deallocate it is all that is needed.
        probe.isReleasedWhenClosed = false

        let selector = NSSelectorFromString("_effectiveCornerRadius")
        guard probe.responds(to: selector),
              let method = class_getInstanceMethod(type(of: probe), selector)
        else { return nil }

        typealias Getter = @convention(c) (AnyObject, Selector) -> CGFloat
        let getter = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let radius = getter(probe, selector)

        // Sanity-check the result before trusting it.
        guard radius > 0, radius < 100 else { return nil }
        return radius
    }
}
