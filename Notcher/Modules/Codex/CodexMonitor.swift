//
//  CodexMonitor.swift
//  Notcher
//
//  Looks for a newer usage record from Codex every few seconds while something
//  is showing it. Polling is subscriber-driven, like the memory readings: a
//  widget that is not on screen costs nothing.
//

import Foundation

@MainActor
final class CodexMonitor: ObservableObject {
    static let shared = CodexMonitor()

    /// Seconds between looks. A look reads a file only if a session has
    /// changed since the last one.
    private static let interval: TimeInterval = 15

    @Published private(set) var usage: CodexUsage = .empty

    private let scanner = CodexSessionScanner()
    private var subscribers = Set<UUID>()
    private var pollTask: Task<Void, Never>?

    private init() {}

    func subscribe() -> UUID {
        let token = UUID()
        subscribers.insert(token)
        if pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    try? await Task.sleep(for: .seconds(Self.interval))
                }
            }
        }
        return token
    }

    func unsubscribe(_ token: UUID) {
        subscribers.remove(token)
        if subscribers.isEmpty {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    /// Look now.
    func refresh() async {
        let fresh = await scanner.latest()
        guard fresh != usage else { return }

        // Worth a line when what there is to read changes, not on every record.
        switch (usage, fresh) {
        case (.reading, .reading): break
        case (_, .reading): Log.shared.log(.info, "Codex: reading usage from its session files")
        case (_, .empty):   Log.shared.log(.info, "Codex: no usage record in its recent sessions")
        case (_, .missing): Log.shared.log(.info, "Codex: no sessions on this Mac")
        }
        usage = fresh
    }
}
