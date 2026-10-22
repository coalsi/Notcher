//
//  MusicNotchView.swift
//  Notcher
//
//  Now-playing content rendered inside the notch.
//

import SwiftUI

struct MusicNotchView: View {
    @ObservedObject var manager: NowPlayingManager
    @ObservedObject var settings: MusicNotchSettings

    private var preset: MusicSizePreset { settings.sizePreset }

    var body: some View {
        HStack(spacing: 8) {
            artworkView

            trackInfo

            if settings.textAlignment == .leading {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, preset.horizontalPadding)
        .padding(.bottom, preset.bottomPadding)
        .opacity(manager.isPlaying ? 1.0 : 0.5)
        .animation(.easeInOut(duration: 0.3), value: manager.title)
        .animation(.easeInOut(duration: 0.2), value: manager.isPlaying)
    }

    @ViewBuilder
    private var artworkView: some View {
        Group {
            if let artwork = manager.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: preset.artworkCornerRadius, style: .continuous)
                    .fill(.white.opacity(0.2))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: preset.artworkSize * 0.44))
                            .foregroundColor(.white.opacity(0.5))
                    }
            }
        }
        .frame(width: preset.artworkSize, height: preset.artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: preset.artworkCornerRadius, style: .continuous))
        .transition(.opacity)
    }

    @ViewBuilder
    private var trackInfo: some View {
        if let title = manager.title {
            VStack(alignment: settings.textAlignment.horizontalAlignment, spacing: 2) {
                Text(title)
                    .font(.system(size: preset.titleFontSize, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: settings.textAlignment.alignment)

                if let artist = manager.artist {
                    Text(artist)
                        .font(.system(size: preset.artistFontSize, weight: .regular, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: settings.textAlignment.alignment)
                }
            }
        } else {
            Text("Not playing")
                .font(.system(size: preset.artistFontSize + 1, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .frame(maxWidth: .infinity, alignment: settings.textAlignment.alignment)
        }
    }
}
