//
//  NowPlayingManager.swift
//  Notcher
//
//  Tracks what Music.app is playing.
//
//  Track metadata arrives via a distributed notification Music.app broadcasts.
//  Artwork is fetched from the local track first, falling back to the iTunes
//  Search API when the file carries no embedded art.
//

import AppKit
import Combine

@MainActor
final class NowPlayingManager: ObservableObject {
    @Published private(set) var title: String?
    @Published private(set) var artist: String?
    @Published private(set) var album: String?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var isPlaying = false

    /// Held in a lock-guarded box so `deinit`, which is nonisolated, can still
    /// unregister the observer.
    private let observerBox = ObserverBox()
    private var artworkTask: Task<Void, Never>?
    /// Track whose artwork we already resolved, so scrubbing does not refetch.
    private var artworkKey: String?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    var hasTrack: Bool { title != nil }

    // MARK: Lifecycle

    /// Idempotent: repeated calls do not stack observers.
    func startObserving() {
        guard !observerBox.hasToken else { return }

        let token = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            // `Notification` is not Sendable, so pull the fields out here and
            // hand only plain strings across to the main actor.
            let info = notification.userInfo
            let title = info?["Name"] as? String
            let artist = info?["Artist"] as? String
            let album = info?["Album"] as? String
            let playing = (info?["Player State"] as? String) == "Playing"

            Task { @MainActor [weak self] in
                self?.apply(title: title, artist: artist, album: album, playing: playing)
            }
        }
        observerBox.store(token)

        readCurrentTrack()
    }

    func stopObserving() {
        observerBox.clear()
        artworkTask?.cancel()
        artworkTask = nil
    }

    deinit {
        observerBox.clear()
        artworkTask?.cancel()
    }

    private func apply(title: String?, artist: String?, album: String?, playing: Bool) {
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = playing

        guard let title else {
            artwork = nil
            artworkKey = nil
            artworkTask?.cancel()
            return
        }

        let key = "\(title)|\(artist ?? "")|\(album ?? "")"
        guard key != artworkKey else { return }
        artworkKey = key

        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let image = await Self.loadArtwork(title: title, artist: artist)
            guard !Task.isCancelled, self.artworkKey == key else { return }
            self.artwork = image
        }
    }

    /// Read the current state directly — the notification only fires on change,
    /// so a module activated mid-song would otherwise show nothing.
    private func readCurrentTrack() {
        let script = """
        tell application "Music"
            if it is running then
                if player state is playing or player state is paused then
                    set trackName to name of current track
                    set trackArtist to artist of current track
                    set trackAlbum to album of current track
                    if player state is playing then
                        return trackName & "||" & trackArtist & "||" & trackAlbum & "||Playing"
                    else
                        return trackName & "||" & trackArtist & "||" & trackAlbum & "||Paused"
                    end if
                end if
            end if
            return "||||||Stopped"
        end tell
        """

        Task { [weak self] in
            let output = await Self.runAppleScript(script)
            guard let self, let output else { return }

            let parts = output.components(separatedBy: "||")
            guard parts.count >= 4 else { return }

            self.apply(
                title: parts[0].isEmpty ? nil : parts[0],
                artist: parts[1].isEmpty ? nil : parts[1],
                album: parts[2].isEmpty ? nil : parts[2],
                playing: parts[3] == "Playing"
            )
        }
    }

    // MARK: Artwork

    private static func loadArtwork(title: String, artist: String?) async -> NSImage? {
        if let local = await loadLocalArtwork() { return local }
        return await loadRemoteArtwork(title: title, artist: artist)
    }

    /// Ask Music.app to export the current track's embedded artwork.
    private static func loadLocalArtwork() async -> NSImage? {
        let path = NSTemporaryDirectory() + "NotcherArtwork-\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: path) }

        let script = """
        tell application "Music"
            try
                if (count of artworks of current track) > 0 then
                    set theArtwork to artwork 1 of current track
                    set artworkData to raw data of theArtwork
                    set theFile to open for access POSIX file "\(path)" with write permission
                    set eof theFile to 0
                    write artworkData to theFile
                    close access theFile
                    return "success"
                end if
            on error
                try
                    close access POSIX file "\(path)"
                end try
            end try
            return "none"
        end tell
        """

        guard await runAppleScript(script) == "success" else { return nil }
        return NSImage(contentsOfFile: path)
    }

    private static func loadRemoteArtwork(title: String, artist: String?) async -> NSImage? {
        var term = title
        if let artist { term += " \(artist)" }

        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&media=music&entity=song&limit=5")
        else { return nil }

        do {
            let (data, _) = try await session.data(from: url)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]], !results.isEmpty
            else { return nil }

            let match = results.first {
                ($0["trackName"] as? String)?.lowercased() == title.lowercased()
            } ?? results[0]

            guard let artworkURL = match["artworkUrl100"] as? String else { return nil }
            let highRes = artworkURL.replacingOccurrences(of: "100x100", with: "600x600")
            guard let imageURL = URL(string: highRes) else { return nil }

            let (imageData, _) = try await session.data(from: imageURL)
            return NSImage(data: imageData)
        } catch {
            return nil
        }
    }

    // MARK: AppleScript

    /// Run a script off the main thread with a hard timeout, so a hung or
    /// permission-blocked Music.app cannot stall the UI.
    private static func runAppleScript(_ source: String) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let state = ResumeGuard()

            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                var value: String?
                if let script = NSAppleScript(source: source) {
                    let descriptor = script.executeAndReturnError(&error)
                    if error == nil {
                        value = descriptor.stringValue
                    }
                }
                if state.claim() {
                    continuation.resume(returning: value)
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                if state.claim() {
                    Log.shared.log(.warn, "AppleScript to Music.app timed out")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// Lock-guarded holder for a notification observer token.
///
/// The token must be reachable from `deinit`, which is nonisolated and so
/// cannot read main-actor state directly.
private final class ObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    var hasToken: Bool {
        lock.lock()
        defer { lock.unlock() }
        return token != nil
    }

    func store(_ newToken: NSObjectProtocol) {
        lock.lock()
        let previous = token
        token = newToken
        lock.unlock()
        if let previous {
            DistributedNotificationCenter.default().removeObserver(previous)
        }
    }

    func clear() {
        lock.lock()
        let previous = token
        token = nil
        lock.unlock()
        if let previous {
            DistributedNotificationCenter.default().removeObserver(previous)
        }
    }
}

/// Ensures a continuation is resumed exactly once across racing callbacks.
private final class ResumeGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { return false }
        used = true
        return true
    }
}
