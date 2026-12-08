//
//  MusicNotchModule.swift
//  Notcher
//
//  Shows the current Music.app track in a notch.
//

import SwiftUI
import Combine

@MainActor
final class MusicNotchModule: NotchModule {
    private let nowPlaying = NowPlaying.shared
    /// Held while the widget is on screen somewhere.
    private var subscription: UUID?
    private var settingsByDisplay: [String: MusicNotchSettings] = [:]
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(id: "musicnotch", name: "Music", icon: "music.note")

        // Keep the menu's status line in step with the current track.
        nowPlaying.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// This display's settings, created on first use.
    func settings(for display: String) -> MusicNotchSettings {
        if let existing = settingsByDisplay[display] { return existing }
        let settings = MusicNotchSettings(display: display)
        settingsByDisplay[display] = settings
        return settings
    }

    override func contentWidth(_ size: NotchSize, on display: String) -> CGFloat {
        MusicNotchView.contentWidth(size)
    }

    /// As tall as the artwork; the notch never goes below its own minimum.
    override func contentHeight(_ size: NotchSize, on display: String) -> CGFloat {
        size.artworkSize
    }

    override func makeContentView(on display: String) -> AnyView {
        AnyView(MusicNotchView(
            nowPlaying: nowPlaying,
            settings: settings(for: display),
            config: DisplayConfig.forDisplay(display)
        ))
    }

    /// Only listen to Music.app while the widget is on screen somewhere.
    override func moduleDidBecomeVisible() {
        if subscription == nil { subscription = nowPlaying.subscribe() }
    }

    override func moduleDidBecomeHidden() {
        if let subscription { nowPlaying.unsubscribe(subscription) }
        subscription = nil
    }

    // MARK: Menu presentation

    override func status(for display: String) -> ModuleStatus {
        guard isEnabled(on: display) else { return .off }
        guard let title = nowPlaying.title else {
            return notchStatus(on: display, detail: "Not playing")
        }
        return notchStatus(on: display, detail: nowPlaying.artist.map { "\(title) — \($0)" } ?? title)
    }

    override func detailView(for display: String) -> AnyView {
        AnyView(MusicDetail(module: self, display: display))
    }
}

// MARK: - Settings page

private struct MusicDetail: View {
    @ObservedObject var module: MusicNotchModule
    let display: String
    @ObservedObject private var settings: MusicNotchSettings

    init(module: MusicNotchModule, display: String) {
        self.module = module
        self.display = display
        self.settings = module.settings(for: display)
    }

    var body: some View {
        NotchPlacementSection(module: module, display: display)

        MenuSection("Appearance") {
            MenuRow("Text alignment") {
                Picker("", selection: $settings.textAlignment) {
                    ForEach(NotchTextAlignment.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }
        }

        MenuSection("Source") {
            MenuFootnote("Reads what Apple Music is playing. macOS will ask for permission to control Music the first time this is switched on.")
        }
    }
}
