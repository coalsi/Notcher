//
//  MusicNotchView.swift
//  Notcher
//
//  The Music widget's content inside a notch: artwork, then title and artist.
//

import SwiftUI

struct MusicNotchView: View {
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var settings: MusicNotchSettings
    @ObservedObject var config: DisplayConfig

    private var size: NotchSize { config.size }

    /// Gap between the artwork and the text. Part of the widget's width.
    static let artworkGap: CGFloat = 8

    /// Width the widget needs: artwork, gap, and a fixed-width text column.
    static func contentWidth(_ size: NotchSize) -> CGFloat {
        size.artworkSize + artworkGap + size.musicTextWidth
    }

    var body: some View {
        HStack(spacing: Self.artworkGap) {
            artworkView
            trackInfo
                .frame(width: size.musicTextWidth, alignment: settings.textAlignment.alignment)
        }
        .opacity(nowPlaying.isPlaying ? 1.0 : 0.5)
        .animation(.easeInOut(duration: 0.3), value: nowPlaying.title)
        .animation(.easeInOut(duration: 0.2), value: nowPlaying.isPlaying)
    }

    @ViewBuilder
    private var artworkView: some View {
        Group {
            if let artwork = nowPlaying.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: size.artworkCornerRadius, style: .continuous)
                    .fill(.white.opacity(0.2))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: size.artworkSize * 0.44))
                            .foregroundColor(.white.opacity(0.5))
                    }
            }
        }
        .frame(width: size.artworkSize, height: size.artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: size.artworkCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private var trackInfo: some View {
        if let title = nowPlaying.title {
            VStack(alignment: settings.textAlignment.horizontalAlignment, spacing: 2) {
                Text(title)
                    .font(.system(size: size.musicTitleFontSize, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let artist = nowPlaying.artist {
                    Text(artist)
                        .font(.system(size: size.musicArtistFontSize, weight: .regular, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else {
            Text("Not playing")
                .font(.system(size: size.musicArtistFontSize + 1, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .lineLimit(1)
        }
    }
}
