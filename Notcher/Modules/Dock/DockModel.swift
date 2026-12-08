//
//  DockModel.swift
//  Notcher
//
//  What the dock shows and what it does when you click.
//
//  Three sections, left to right, like Apple's Dock:
//    1. Pinned apps — Finder, then the dock's own list, in order.
//    2. Apps that are running but not pinned, in the order they were opened.
//    3. Trash.
//  Then, if it is switched on, the info block.
//

import AppKit
import Combine

@MainActor
final class DockModel: ObservableObject {
    let settings: DockSettings
    private(set) var metrics: DockMetrics

    /// Readings for the info block; sampled only while a column shows them.
    let stats = DockStats()
    let nowPlaying = NowPlaying.shared
    private var nowPlayingSubscription: UUID?
    /// Whether Music has a track loaded; the Now Playing column shows only then.
    private var hasTrack = false

    @Published private(set) var layout: DockLayout
    /// Item ids of running apps.
    @Published private(set) var running: Set<String> = []
    @Published private(set) var frontmost: String?
    /// Item ids of apps that are starting up.
    @Published private(set) var launching: Set<String> = []
    @Published private(set) var hovered: String?
    @Published private(set) var pressed: String?
    @Published private(set) var pressedInfo: InfoColumn?
    /// Icons lifted out of the dock by Slim's hover. The dock hides its own
    /// copy of these while they are up.
    @Published private(set) var raised: Set<String> = []
    /// The icon flying back to its place after a drag. The dock hides its own
    /// copy until it lands.
    @Published private(set) var landing: String?
    @Published private(set) var trashFull = false
    /// Where a dragged app would land among the pinned apps. A gap opens there.
    @Published private(set) var dropIndex: Int?
    /// The app or Trash that files dragged from another app would be dropped
    /// on. It is highlighted in place (not raised: a raised icon's window
    /// would take the drop away from the dock).
    @Published private(set) var dropTarget: String?
    /// The icon being dragged, if any. It is out of the dock until it lands.
    @Published private(set) var dragging: String?

    /// Finder, then the dock's own list, in order.
    private(set) var pinned: [DockItem] = []
    private var extras: [DockItem] = []
    private var apps: [String: NSRunningApplication] = [:]
    private var icons: [String: NSImage] = [:]
    /// The longest an app counts as starting up, in seconds.
    nonisolated private static let launchLimit: TimeInterval = 20

    /// Apps the dock asked to open that have not appeared as running yet.
    private var pendingLaunches: Set<String> = []
    /// Looks again when an app still starting up runs out of time.
    private var launchCheck: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var trashTimer: Timer?

    init(settings: DockSettings) {
        self.settings = settings
        let tile = AppleDock.tileSize() ?? 50
        let metrics = DockMetrics(style: settings.style, iconSize: min(max(tile, 32), 96))
        self.metrics = metrics
        layout = DockLayout(sections: [], metrics: metrics)
        pinned = loadPinned()
    }

    // MARK: Lifecycle

    /// Begin following running apps, the Trash, the settings and — if the info
    /// block needs them — Music and the system readings.
    func start() {
        guard observers.isEmpty else { return }

        // @Published emits before the change, so use the value passed in.
        settings.$style
            .removeDuplicates()
            .sink { [weak self] style in
                guard let self else { return }
                self.metrics.style = style
                self.rebuildLayout()
            }
            .store(in: &cancellables)
        settings.$showsInfo.combineLatest(settings.$infoColumns)
            .sink { [weak self] shows, columns in
                self?.infoChanged(to: shows ? columns : [])
            }
            .store(in: &cancellables)
        nowPlaying.$title
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] hasTrack in
                guard let self else { return }
                self.hasTrack = hasTrack
                self.rebuildLayout()
            }
            .store(in: &cancellables)

        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.willLaunchApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            })
        }

        refreshRunning()
        updatePolling()
    }

    /// Stop everything `start` began. The model can be started again.
    func stop() {
        cancellables.removeAll()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        launchCheck?.cancel()
        launchCheck = nil
        infoChanged(to: [])
    }

    /// Whether anyone can see the dock. While it is out of sight or the
    /// displays are asleep, the readings and the Trash are not looked at; both
    /// are brought up to date the moment it is back.
    var isOnScreen = true {
        didSet { if oldValue != isOnScreen { updatePolling() } }
    }

    private func updatePolling() {
        let watching = !observers.isEmpty && isOnScreen
        if watching, shownColumns.contains(where: \.isReading) {
            stats.start()
        } else {
            stats.stop()
        }
        watchTrash(watching)
    }

    // MARK: State

    func runningApp(for item: DockItem) -> NSRunningApplication? {
        apps[item.id]
    }

    func icon(for item: DockItem) -> NSImage {
        if item.kind == .trash {
            return trashFull ? Self.trashFullIcon : Self.trashEmptyIcon
        }
        if let cached = icons[item.id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: item.url.path)
        // A large nominal size makes SwiftUI draw from the high-resolution
        // representation instead of scaling up the 32-point one.
        image.size = NSSize(width: 256, height: 256)
        icons[item.id] = image
        return image
    }

    private func rebuildLayout() {
        // An icon being dragged leaves the dock while it is in the air.
        var pinnedSection = pinned.filter { $0.id != dragging }
        let extrasSection = extras.filter { $0.id != dragging }
        if let dropIndex {
            pinnedSection.insert(.placeholder, at: min(max(dropIndex, 1), pinnedSection.count))
        }
        let new = DockLayout(
            sections: [pinnedSection, extrasSection, [DockItem.trash]],
            infoColumns: InfoColumn.allCases.filter { shownColumns.contains($0) && ($0 != .nowPlaying || hasTrack) },
            metrics: metrics
        )
        if new != layout { layout = new }
    }

    // MARK: Info block

    /// The columns switched on, whether or not each has something to show.
    private var shownColumns: Set<InfoColumn> = []

    /// Readings are taken, and Music followed, only for columns that are on.
    private func infoChanged(to columns: Set<InfoColumn>) {
        shownColumns = columns
        updatePolling()

        if columns.contains(.nowPlaying) {
            if nowPlayingSubscription == nil { nowPlayingSubscription = nowPlaying.subscribe() }
        } else if let subscription = nowPlayingSubscription {
            nowPlaying.unsubscribe(subscription)
            nowPlayingSubscription = nil
        }

        rebuildLayout()
    }

    func pressInfo(_ column: InfoColumn?) {
        if pressedInfo != column { pressedInfo = column }
    }

    /// Acts only if the button comes up over the column it went down on.
    func releaseInfo(over column: InfoColumn?) {
        defer { pressInfo(nil) }
        guard let pressed = pressedInfo, pressed == column else { return }
        openInfo(pressed)
    }

    /// Now Playing plays or pauses; the connection opens Network settings; the
    /// clock opens Calendar; the readings open Activity Monitor.
    private func openInfo(_ column: InfoColumn) {
        switch column {
        case .nowPlaying:
            nowPlaying.playPause()
        case .connection:
            if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        case .clock:
            openApp(bundleID: "com.apple.iCal")
        case .cpu, .memory, .network:
            openApp(bundleID: "com.apple.ActivityMonitor")
        }
    }

    private func openApp(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    // MARK: Pinned apps
    //
    // The dock keeps its own list, so apps can be added and removed without
    // touching Apple's Dock. It starts as a copy of Apple's Dock; Finder is
    // always first and is not stored.

    func isPinned(_ item: DockItem) -> Bool {
        pinned.contains { $0.id == item.id }
    }

    private func loadPinned() -> [DockItem] {
        guard let stored = settings.pinnedApps else {
            let imported = AppleDock.pinnedApps()
            savePinned(imported)
            return imported
        }
        return [.finder] + stored.compactMap(DockItem.init(stored:)).filter { $0.id != DockItem.finder.id }
    }

    private func savePinned(_ items: [DockItem]) {
        settings.pinnedApps = items.filter { $0.id != DockItem.finder.id && $0.kind == .app }.map(\.stored)
    }

    /// Start over from the apps in Apple's Dock.
    func reloadFromAppleDock() {
        pinned = AppleDock.pinnedApps()
        savePinned(pinned)
        icons.removeAll()
        refreshRunning()
    }

    /// Unpin an app. If it is running it stays, among the unpinned apps.
    func removeFromDock(_ item: DockItem) {
        guard item.id != DockItem.finder.id, isPinned(item) else { return }
        if dragging == item.id {
            dragging = nil
            dropIndex = nil
        }
        pinned.removeAll { $0.id == item.id }
        savePinned(pinned)
        refreshRunning()
    }

    /// Pin a running app at the end of the pinned apps.
    func keepInDock(_ item: DockItem) {
        guard item.kind == .app, !isPinned(item) else { return }
        pinned.append(item)
        extras.removeAll { $0.id == item.id }
        savePinned(pinned)
        refreshRunning()
    }

    /// Pin apps dropped on the dock at `index` among the pinned apps. An app
    /// that is already pinned moves there instead.
    func addApps(_ urls: [URL], at index: Int) {
        var position = min(max(index, 1), pinned.count)
        for url in urls where url.pathExtension == "app" {
            let item = DockItem.app(
                url: url,
                name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                bundleID: Bundle(url: url)?.bundleIdentifier
            )
            guard item.id != DockItem.finder.id else { continue }
            if let existing = pinned.firstIndex(where: { $0.id == item.id }) {
                pinned.remove(at: existing)
                if existing < position { position -= 1 }
            }
            pinned.insert(item, at: position)
            extras.removeAll { $0.id == item.id }
            position += 1
        }
        savePinned(pinned)
        refreshRunning()
    }

    // MARK: Dropping files

    /// Where an app dropped at `x` (dock window coordinates) would go: after
    /// every pinned icon whose middle is left of it. Past the pinned apps it
    /// goes at their end.
    func pinnedInsertionIndex(atX x: CGFloat) -> Int {
        let pinnedIDs = Set(pinned.map(\.id))
        let left = layout.slots.filter { pinnedIDs.contains($0.id) && $0.rect.midX < x }.count
        return max(left, 1)
    }

    func setDropIndex(_ index: Int?) {
        guard dropIndex != index else { return }
        dropIndex = index
        rebuildLayout()
    }

    func setDropTarget(_ id: String?) {
        if dropTarget != id { dropTarget = id }
    }

    /// Whether `x` (dock window coordinates) is over the pinned apps, gap
    /// included, rather than the running apps, Trash or info block after them.
    func isOverPinnedApps(atX x: CGFloat) -> Bool {
        let pinnedIDs = Set(pinned.map(\.id))
        let section = layout.slots.filter { pinnedIDs.contains($0.id) || $0.item.kind == .placeholder }
        guard let last = section.last else { return false }
        return x < last.rect.maxX + layout.metrics.dividerSpacing
    }

    /// Files dropped on an app open in it; on the Trash, they go in the Trash.
    func drop(_ urls: [URL], on item: DockItem) {
        switch item.kind {
        case .app:
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(urls, withApplicationAt: item.url, configuration: configuration)
        case .trash:
            NSWorkspace.shared.recycle(urls)
        case .placeholder:
            break
        }
    }

    // MARK: Dragging icons
    //
    // Like Apple's Dock: an icon dragged along the dock leaves a gap that
    // follows the pointer, and lands in it. A running app that is not pinned
    // gets pinned by dragging it among the pinned apps. Dragging a pinned app
    // off the dock removes it (see DockDragController).

    /// Lift `item` out of the dock. A pinned app leaves a gap where it was.
    func beginDrag(_ item: DockItem) {
        dragging = item.id
        let remaining = pinned.filter { $0.id != item.id }
        dropIndex = pinned.firstIndex { $0.id == item.id }.map { min($0, remaining.count) }
        rebuildLayout()
    }

    /// Put the dragged icon back where it came from.
    func cancelDrag() {
        dragging = nil
        dropIndex = nil
        rebuildLayout()
    }

    /// Land the dragged `item` in the gap at `index` among the pinned apps,
    /// pinning it if it was not.
    func placeDragged(_ item: DockItem, at index: Int) {
        pinned.removeAll { $0.id == item.id }
        extras.removeAll { $0.id == item.id }
        pinned.insert(item, at: min(max(index, 1), pinned.count))
        dragging = nil
        dropIndex = nil
        savePinned(pinned)
        refreshRunning()
    }

    func setRaised(_ id: String, _ isRaised: Bool) {
        guard raised.contains(id) != isRaised else { return }
        if isRaised { raised.insert(id) } else { raised.remove(id) }
    }

    func setLanding(_ id: String?) {
        if landing != id { landing = id }
    }

    // MARK: Running apps

    private func refreshRunning() {
        let regular = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }

        var newApps: [String: NSRunningApplication] = [:]
        var unpinned: [DockItem] = []

        for app in regular {
            if let item = pinned.first(where: { $0.matches(app) }) {
                newApps[item.id] = app
                continue
            }
            guard let url = app.bundleURL else { continue }
            let item = DockItem.app(url: url, name: app.localizedName, bundleID: app.bundleIdentifier)
            guard newApps[item.id] == nil else { continue }
            newApps[item.id] = app
            unpinned.append(item)
        }

        // Unpinned apps keep their places; newcomers join at the end.
        let stillRunning = extras.filter { newApps[$0.id] != nil }
        let known = Set(stillRunning.map(\.id))
        extras = stillRunning + unpinned.filter { !known.contains($0.id) }
        apps = newApps

        let runningIDs = Set(newApps.keys)
        if running != runningIDs { running = runningIDs }

        // Starting up: asked to open and not here yet, or here and not yet
        // finished launching.
        let now = Date()
        var newLaunching = pendingLaunches.subtracting(runningIDs)
        var soonest: TimeInterval?
        for (id, app) in newApps where !app.isFinishedLaunching {
            guard let left = Self.startingUpTime(launched: app.launchDate, now: now) else { continue }
            newLaunching.insert(id)
            soonest = min(soonest ?? left, left)
        }
        if launching != newLaunching { launching = newLaunching }

        launchCheck?.cancel()
        launchCheck = soonest.map { delay in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.refreshRunning()
            }
        }

        let front = NSWorkspace.shared.frontmostApplication.flatMap { app in
            newApps.first { $0.value == app }?.key
        }
        if frontmost != front { frontmost = front }

        rebuildLayout()
    }

    /// How much longer an app that has not finished launching counts as
    /// starting up, or nil once it has had long enough. Some apps never say
    /// they have finished — one waiting at an open panel, for instance — and
    /// would otherwise pulse, and keep the dock redrawing, for as long as
    /// they run.
    nonisolated static func startingUpTime(launched: Date?, now: Date) -> TimeInterval? {
        guard let launched else { return nil }
        let left = launchLimit - now.timeIntervalSince(launched)
        return left > 0 ? left : nil
    }

    // MARK: Actions

    func open(_ item: DockItem) {
        switch item.kind {
        case .placeholder:
            return

        case .trash:
            NSWorkspace.shared.open(DockItem.trashURL)

        case .app:
            let id = item.id
            if !running.contains(id) {
                pendingLaunches.insert(id)
                launching.insert(id)
                // Give up on the launch animation if the app never shows up.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(Self.launchLimit))
                    guard let self, self.pendingLaunches.remove(id) != nil else { return }
                    self.refreshRunning()
                }
            }

            // Opening a running app activates it and asks it to reopen, which
            // brings up a window if it has none — the same as Apple's Dock.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: item.url, configuration: configuration) { [weak self] _, error in
                let message = error?.localizedDescription
                Task { @MainActor in
                    if let message {
                        Log.shared.log(.warn, "Dock: opening \(id) failed — \(message)")
                    }
                    guard let self else { return }
                    self.pendingLaunches.remove(id)
                    self.refreshRunning()
                }
            }
        }
    }

    func revealInFinder(_ item: DockItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    // MARK: Pointer

    // Points are in the dock window's coordinates; ids come from a raised icon,
    // which sits outside the dock window.

    func hover(at point: CGPoint?) {
        hover(id: point.flatMap { layout.item(at: $0)?.id })
    }

    func hover(id: String?) {
        if hovered != id { hovered = id }
    }

    func press(at point: CGPoint) {
        press(id: layout.item(at: point)?.id)
    }

    func press(id: String?) {
        if pressed != id { pressed = id }
    }

    /// Dragging off the pressed icon cancels the click.
    func drag(at point: CGPoint) {
        drag(over: layout.item(at: point)?.id)
    }

    func drag(over id: String?) {
        guard let pressed, id != pressed else { return }
        self.pressed = nil
    }

    func release(at point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        release(over: layout.item(at: point)?.id, modifiers: modifiers)
    }

    /// Acts only if the button comes up over the icon it went down on.
    func release(over id: String?, modifiers: NSEvent.ModifierFlags) {
        defer { press(id: nil) }
        guard let pressed, id == pressed, let item = layout.slot(for: pressed)?.item else { return }
        if modifiers.contains(.command) {
            revealInFinder(item)
        } else {
            open(item)
        }
    }

    func clearPointer() {
        hover(id: nil)
        press(id: nil)
        pressInfo(nil)
    }

    // MARK: Trash

    private static let trashEmptyIcon: NSImage =
        NSImage(named: NSImage.trashEmptyName) ?? NSWorkspace.shared.icon(forFile: DockItem.trashURL.path)
    private static let trashFullIcon: NSImage =
        NSImage(named: NSImage.trashFullName) ?? trashEmptyIcon

    /// Check now, and every few seconds, whether the Trash has anything in it.
    /// macOS may not let Notcher look inside the Trash; then the icon stays
    /// empty and nothing is polled.
    private func watchTrash(_ watch: Bool) {
        guard watch else {
            trashTimer?.invalidate()
            trashTimer = nil
            return
        }
        guard trashTimer == nil, refreshTrash() else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.refreshTrash() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        trashTimer = timer
    }

    /// Returns false if the Trash cannot be read.
    private func refreshTrash() -> Bool {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: DockItem.trashURL.path) else {
            trashTimer?.invalidate()
            trashTimer = nil
            return false
        }
        let full = contents.contains { $0 != ".DS_Store" }
        if trashFull != full { trashFull = full }
        return true
    }
}
