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
    let settings = MusicNotchSettings()
    private let manager = NowPlayingManager()
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(
            id: "musicnotch",
            name: "Music",
            icon: "music.note",
            displayIDKey: "notcher.musicnotch.displayID"
        )

        settings.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.setNeedsReconcile() }
            }
            .store(in: &cancellables)

        // Keep the menu's status line in step with the current track.
        manager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    override func currentMetrics() -> NotchMetrics {
        let preset = settings.sizePreset
        return NotchMetrics(
            width: preset.notchWidth,
            height: preset.notchHeight,
            earSize: preset.earSize,
            // Matches the OS window radius regardless of notch size.
            bottomCornerRadius: SystemAppearance.windowCornerRadius
        )
    }

    override func makeContentView() -> AnyView {
        AnyView(MusicNotchView(manager: manager, settings: settings))
    }

    /// Only listen to Music.app while the notch is visible.
    override func moduleDidBecomeVisible() {
        manager.startObserving()
    }

    override func moduleDidBecomeHidden() {
        manager.stopObserving()
    }

    // MARK: Menu presentation

    override var status: ModuleStatus {
        guard isEnabled else { return .off }
        guard let title = manager.title else {
            return notchStatus(detail: "Not playing")
        }
        let detail = manager.artist.map { "\(title) — \($0)" } ?? title
        return notchStatus(detail: detail)
    }

    override var detailView: AnyView {
        AnyView(MusicDetail(module: self))
    }

    var nowPlaying: NowPlayingManager { manager }
}

// MARK: - Settings page

private struct MusicDetail: View {
    @ObservedObject var module: MusicNotchModule
    @ObservedObject private var coordinator = DisplayCoordinator.shared
    @ObservedObject private var settings: MusicNotchSettings

    init(module: MusicNotchModule) {
        self.module = module
        self.settings = module.settings
    }

    var body: some View {
        MenuSection("Placement") {
            MenuRow("Display") {
                Picker("", selection: Binding(
                    get: { module.assignedDisplayID },
                    set: { module.assignedDisplayID = $0 }
                )) {
                    ForEach(module.selectableDisplays(coordinator.topology)) { display in
                        Text(display.name).tag(display.id)
                    }
                }
                .pickerStyle(.menu)
            }

            MenuRow("Size") {
                Picker("", selection: $settings.sizePreset) {
                    ForEach(MusicSizePreset.allCases, id: \.self) {
                        Text($0.displayName).tag($0)
                    }
                }
                .pickerStyle(.menu)
            }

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
