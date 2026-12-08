//
//  NowPlaying.swift
//  Notcher
//
//  What Music.app is playing. One shared reader serves the Music widget in the
//  notch and the Now Playing column in the dock.
//
//  - Track changes arrive as a distributed notification Music broadcasts
//    (com.apple.Music.playerInfo), so nothing is polled.
//  - The current track is read once with AppleScript when watching starts,
//    since the notification only fires on a change.
//  - Artwork comes from the track itself, falling back to the iTunes Search
//    API when the file carries none (streamed tracks often don't).
//
//  Music is only asked anything while it is running, so Notcher never launches
//  it, and only while something is subscribed, so a hidden widget costs
//  nothing. The first question makes macOS ask for permission to control Music.
//

import AppKit

@MainActor
final class NowPlaying: ObservableObject {
    static let shared = NowPlaying()

    @Published private(set) var title: String?
    @Published private(set) var artist: String?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var isPlaying = false

    private static let musicID = "com.apple.Music"
    /// Separates the fields of the AppleScript reply. A control character, so
    /// it cannot turn up inside a track's name.
    private static let fieldSeparator = "\u{1F}"

    private var subscribers = Set<UUID>()
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// The track whose artwork is loaded or loading, so a pause or a scrub
    /// does not fetch it again.
    private var artworkKey: String?
    private var artworkTask: Task<Void, Never>?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    private static var musicIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: musicID).isEmpty
    }

    private init() {}

    // MARK: Subscriptions

    /// Start following Music for as long as the returned token is held.
    func subscribe() -> UUID {
        let token = UUID()
        subscribers.insert(token)
        if observers.isEmpty { startObserving() }
        return token
    }

    func unsubscribe(_ token: UUID) {
        subscribers.remove(token)
        if subscribers.isEmpty { stopObserving() }
    }

    /// Play or pause Music.
    func playPause() {
        guard Self.musicIsRunning else { return }
        Task { _ = await Self.runAppleScript("tell application \"Music\" to playpause") }
    }

    // MARK: Observing

    private func startObserving() {
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
        ) { [weak self] notification in
            // `Notification` is not Sendable; take plain strings out here.
            let info = notification.userInfo
            let state = info?["Player State"] as? String
            let title = state == "Stopped" ? nil : info?["Name"] as? String
            let artist = info?["Artist"] as? String
            let album = info?["Album"] as? String
            MainActor.assumeIsolated {
                self?.apply(title: title, artist: artist, album: album, playing: state == "Playing")
            }
        }))

        // Music quitting does not always send a "Stopped" first.
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                if bundleID == NowPlaying.musicID {
                    self?.apply(title: nil, artist: nil, album: nil, playing: false)
                }
            }
        }))

        readCurrentTrack()
    }

    private func stopObserving() {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers.removeAll()
        apply(title: nil, artist: nil, album: nil, playing: false)
    }

    private func apply(title: String?, artist: String?, album: String?, playing: Bool) {
        if self.title != title { self.title = title }
        if self.artist != artist { self.artist = artist }
        if isPlaying != playing { isPlaying = playing }

        guard let title else {
            artworkTask?.cancel()
            artworkTask = nil
            artworkKey = nil
            if artwork != nil { artwork = nil }
            return
        }

        let key = "\(title)|\(artist ?? "")|\(album ?? "")"
        guard key != artworkKey else { return }
        artworkKey = key
        artwork = nil

        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let data = await Self.artworkData(title: title, artist: artist)
            guard !Task.isCancelled, let self, self.artworkKey == key else { return }
            self.artwork = data.flatMap(NSImage.init(data:))
        }
    }

    private func readCurrentTrack() {
        guard Self.musicIsRunning else { return }
        // Each field is read on its own: a track with no artist would
        // otherwise fail the whole reply.
        let script = """
        tell application "Music"
            if it is running then
                if player state is playing or player state is paused then
                    set sep to character id 31
                    set trackName to ""
                    set trackArtist to ""
                    set trackAlbum to ""
                    try
                        set trackName to (name of current track) as text
                    end try
                    try
                        set trackArtist to (artist of current track) as text
                    end try
                    try
                        set trackAlbum to (album of current track) as text
                    end try
                    if player state is playing then
                        return trackName & sep & trackArtist & sep & trackAlbum & sep & "Playing"
                    end if
                    return trackName & sep & trackArtist & sep & trackAlbum & sep & "Paused"
                end if
            end if
            return ""
        end tell
        """
        Task { [weak self] in
            guard let output = await Self.runAppleScript(script) else { return }
            // Unsubscribed while Music was answering.
            guard let self, !self.observers.isEmpty else { return }
            let track = Self.parseTrack(output)
            self.apply(title: track?.title, artist: track?.artist, album: track?.album, playing: track?.playing ?? false)
        }
    }

    /// Decode the reply of the current-track script. Nil when nothing is loaded.
    static func parseTrack(_ reply: String) -> (title: String, artist: String?, album: String?, playing: Bool)? {
        let parts = reply.components(separatedBy: fieldSeparator)
        guard parts.count == 4, !parts[0].isEmpty else { return nil }
        return (parts[0], parts[1].isEmpty ? nil : parts[1], parts[2].isEmpty ? nil : parts[2], parts[3] == "Playing")
    }

    // MARK: Artwork

    private static func artworkData(title: String, artist: String?) async -> Data? {
        if let local = await localArtworkData() { return local }
        return await remoteArtworkData(title: title, artist: artist)
    }

    /// Ask Music to write the current track's embedded artwork to a file.
    private static func localArtworkData() async -> Data? {
        guard musicIsRunning else { return nil }
        let path = NSTemporaryDirectory() + "NotcherArtwork-\(UUID().uuidString).png"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let script = """
        tell application "Music"
            try
                if (count of artworks of current track) > 0 then
                    set artworkData to raw data of artwork 1 of current track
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
        return FileManager.default.contents(atPath: path)
    }

    private static func remoteArtworkData(title: String, artist: String?) async -> Data? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: artist.map { "\(title) \($0)" } ?? title),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url else { return nil }

        do {
            let (data, _) = try await session.data(from: url)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]], !results.isEmpty else { return nil }
            let match = results.first { ($0["trackName"] as? String)?.lowercased() == title.lowercased() } ?? results[0]
            guard let small = match["artworkUrl100"] as? String,
                  let imageURL = URL(string: small.replacingOccurrences(of: "100x100", with: "600x600")) else { return nil }
            let (imageData, _) = try await session.data(from: imageURL)
            return imageData
        } catch {
            return nil
        }
    }

    // MARK: AppleScript

    /// Runs off the main thread with a hard timeout, so a hung or
    /// permission-blocked Music cannot stall the interface.
    private static func runAppleScript(_ source: String) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = ResumeOnce()
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let value = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
                if once.claim() { continuation.resume(returning: error == nil ? value : nil) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                if once.claim() {
                    Log.shared.log(.warn, "AppleScript to Music timed out")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// Makes sure a continuation is resumed exactly once across racing callbacks.
private final class ResumeOnce: @unchecked Sendable {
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
