//
//  PointerTracker.swift
//  Notcher
//
//  Tells its subscribers whenever the pointer may have moved.
//
//  Everything Notcher draws ignores the mouse unless it is over something
//  clickable, so nothing can rely on its own windows receiving move events.
//  Position comes from here instead: a global monitor for moves aimed at other
//  apps, a local one for moves over Notcher's own windows, and a slow timer as
//  a backstop for what a move event cannot report — something appearing under
//  a still pointer, a missed event, a display reconfiguration. None of these
//  needs a permission.
//
//  One set of monitors serves every subscriber, and they run only while there
//  is at least one.
//

import AppKit

@MainActor
final class PointerTracker {
    static let shared = PointerTracker()

    private var handlers: [UUID: () -> Void] = [:]
    private var monitors: [Any] = []
    private var backstop: Timer?

    private init() {}

    /// Call `handler` on every pointer move, and about once a second besides.
    func subscribe(_ handler: @escaping () -> Void) -> UUID {
        let token = UUID()
        handlers[token] = handler
        if monitors.isEmpty { start() }
        return token
    }

    func unsubscribe(_ token: UUID) {
        handlers.removeValue(forKey: token)
        if handlers.isEmpty { stop() }
    }

    private func notify() {
        for handler in handlers.values { handler() }
    }

    private func start() {
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]

        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.notify() }
        }) {
            monitors.append(global)
        }

        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.notify() }
            return event
        }) {
            monitors.append(local)
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.notify() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        backstop = timer
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        backstop?.invalidate()
        backstop = nil
    }
}
