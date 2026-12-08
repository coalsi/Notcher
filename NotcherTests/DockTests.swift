//
//  DockTests.swift
//  NotcherTests
//
//  The dock's layout, its pinned apps and its settings. Nothing here puts a
//  window on screen or goes near Apple's Dock.
//

import Foundation
import Testing

/// Settings backed by a throwaway defaults domain, removed afterwards.
@MainActor
private func withScratchSettings(_ body: (DockSettings, UserDefaults) throws -> Void) rethrows {
    let name = UserDefaults.scratchDomain()
    let defaults = UserDefaults(suiteName: name)!
    defer { UserDefaults.discardDomain(name) }
    try body(DockSettings(defaults: defaults), defaults)
}

private func app(_ name: String) -> DockItem {
    .app(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name, bundleID: "test.\(name)")
}

@Suite struct DockLaunchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func anAppJustLaunchedIsStartingUp() {
        #expect(DockModel.startingUpTime(launched: now.addingTimeInterval(-5), now: now) == 15)
    }

    @Test func anAppThatNeverFinishesLaunchingStopsCounting() {
        #expect(DockModel.startingUpTime(launched: now.addingTimeInterval(-20), now: now) == nil)
        #expect(DockModel.startingUpTime(launched: now.addingTimeInterval(-86_400), now: now) == nil)
    }

    @Test func anAppWithNoLaunchTimeIsNotStartingUp() {
        #expect(DockModel.startingUpTime(launched: nil, now: now) == nil)
    }
}

@Suite struct DockMetricsTests {
    @Test func heightsFollowTheStyle() {
        #expect(DockMetrics(style: .full, iconSize: 50).height == 76)
        // 14 above, and 55% of the icon showing.
        #expect(DockMetrics(style: .slim, iconSize: 50).height == 42)
    }

    @Test func radiusNeverExceedsHalfTheHeight() {
        #expect(DockMetrics(style: .full, iconSize: 50).radius == 30)
        #expect(DockMetrics(style: .slim, iconSize: 50).radius == 21)
    }

    @Test func aRaisedSlimIconShowsWhole() {
        let m = DockMetrics(style: .slim, iconSize: 50)
        #expect(m.raisedOverhang == m.raisedBottomInset + m.iconSize - m.height)
        #expect(m.raisedOverhang > 0)
    }
}

@Suite struct DockLayoutTests {
    private let metrics = DockMetrics(style: .full, iconSize: 50)

    @Test func sectionsRunLeftToRightWithADividerBetween() {
        let layout = DockLayout(sections: [[app("A"), app("B")], [app("C")]], metrics: metrics)

        #expect(layout.slots.map(\.rect.minX) == [48, 106, 181])
        #expect(layout.dividers == [168.5])
        #expect(layout.windowSize == CGSize(width: 279, height: 76))
        // The body sits between the two ears.
        #expect(layout.bodyRect == CGRect(x: 30, y: 0, width: 219, height: 76))
    }

    @Test func emptySectionsLeaveNoDivider() {
        let layout = DockLayout(sections: [[app("A")], [], [app("C")]], metrics: metrics)
        #expect(layout.slots.count == 2)
        #expect(layout.dividers.count == 1)
    }

    @Test func everyIconIsHitWhereItIsDrawn() {
        let layout = DockLayout(sections: [[app("A"), app("B")], [app("C")]], metrics: metrics)
        for slot in layout.slots {
            #expect(layout.item(at: CGPoint(x: slot.rect.midX, y: slot.rect.midY)) == slot.item)
        }
    }

    @Test func theGapBetweenIconsBelongsToTheNearerOne() {
        let layout = DockLayout(sections: [[app("A"), app("B")]], metrics: metrics)
        // A ends at 98, B starts at 106.
        #expect(layout.item(at: CGPoint(x: 101, y: 30))?.name == "A")
        #expect(layout.item(at: CGPoint(x: 103, y: 30))?.name == "B")
    }

    @Test func theEarsAreNotTheDock() {
        let layout = DockLayout(sections: [[app("A")]], metrics: metrics)
        #expect(layout.item(at: CGPoint(x: 10, y: 30)) == nil)
        #expect(layout.infoColumn(at: CGPoint(x: 10, y: 30)) == nil)
    }

    @Test func infoColumnsFollowTheIcons() {
        let layout = DockLayout(sections: [[app("A")]], infoColumns: [.clock, .cpu], metrics: metrics)

        #expect(layout.info.map(\.column) == [.clock, .cpu])
        #expect(layout.dividers.count == 1)
        let lastIcon = layout.slots[0].rect.maxX
        #expect(layout.info.allSatisfy { $0.rect.minX > lastIcon })
        for slot in layout.info {
            #expect(layout.infoColumn(at: CGPoint(x: slot.rect.midX, y: slot.rect.midY)) == slot.column)
            #expect(slot.rect.width == metrics.infoWidth(slot.column))
        }
        // An info column is not an icon.
        #expect(layout.item(at: CGPoint(x: layout.info[0].rect.midX, y: 30)) == nil)
    }

    @Test func aPlaceholderHoldsRoomButCannotBeHit() {
        let layout = DockLayout(sections: [[app("A"), .placeholder, app("B")]], metrics: metrics)
        #expect(layout.slots.count == 3)
        let gap = layout.slots[1].rect
        #expect(layout.item(at: CGPoint(x: gap.midX, y: gap.midY)) == nil)
    }
}

@Suite @MainActor struct DockSettingsTests {
    @Test func startsSlimHidingAndShowingEverything() {
        withScratchSettings { settings, _ in
            #expect(settings.style == .slim)
            #expect(settings.autoHide)
            #expect(settings.showsInfo)
            #expect(settings.infoColumns == Set(InfoColumn.allCases))
            #expect(settings.pinnedApps == nil)
            #expect(settings.display == nil)
        }
    }

    @Test func changesAreRemembered() {
        withScratchSettings { settings, defaults in
            settings.style = .full
            settings.autoHide = false
            settings.showsInfo = false
            settings.setColumn(.network, shown: false)
            settings.setColumn(.clock, shown: false)
            settings.setColumn(.clock, shown: true)
            settings.display = "display-key"

            let reread = DockSettings(defaults: defaults)
            #expect(reread.style == .full)
            #expect(!reread.autoHide)
            #expect(!reread.showsInfo)
            #expect(reread.infoColumns == Set(InfoColumn.allCases).subtracting([.network]))
            #expect(reread.display == "display-key")
        }
    }
}

@Suite @MainActor struct DockModelTests {
    /// Three apps every Mac has, as the dock itself would describe them.
    private static func systemApps() throws -> [DockItem] {
        try ["Calculator", "TextEdit", "Preview"].map { name in
            let url = URL(fileURLWithPath: "/System/Applications/\(name).app")
            try #require(FileManager.default.fileExists(atPath: url.path))
            return DockItem.app(url: url, name: name, bundleID: Bundle(url: url)?.bundleIdentifier)
        }
    }

    @Test func pinnedAppsLoadInOrderAfterFinder() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = [apps[0].stored, apps[1].stored]
            let model = DockModel(settings: settings)
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[0].id, apps[1].id])
            #expect(model.isPinned(apps[0]))
            #expect(!model.isPinned(apps[2]))
        }
    }

    @Test func anAppThatWasDeletedIsLeftOut() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = [["path": "/nowhere/Gone.app", "name": "Gone"], apps[0].stored]
            #expect(DockModel(settings: settings).pinned.map(\.id) == [DockItem.finder.id, apps[0].id])
        }
    }

    @Test func removingUnpinsAndSaves() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, defaults in
            settings.pinnedApps = apps.map(\.stored)
            let model = DockModel(settings: settings)

            model.removeFromDock(apps[1])
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[0].id, apps[2].id])

            // A new dock reading the same settings agrees.
            #expect(DockModel(settings: DockSettings(defaults: defaults)).pinned.map(\.id) == model.pinned.map(\.id))
        }
    }

    @Test func finderStaysPut() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = [apps[0].stored]
            let model = DockModel(settings: settings)

            model.removeFromDock(.finder)
            #expect(model.pinned.first?.id == DockItem.finder.id)

            // Nothing can be dropped in front of it either.
            model.addApps([apps[1].url], at: 0)
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[1].id, apps[0].id])
        }
    }

    @Test func droppingAnAppPinsItWhereItLands() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = [apps[0].stored, apps[1].stored]
            let model = DockModel(settings: settings)

            model.addApps([apps[2].url], at: 2)
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[0].id, apps[2].id, apps[1].id])

            // Dropping one that is already there moves it rather than doubling it.
            model.addApps([apps[0].url], at: 4)
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[2].id, apps[1].id, apps[0].id])

            // Only apps can be pinned.
            model.addApps([URL(fileURLWithPath: "/etc/hosts")], at: 1)
            #expect(model.pinned.count == 4)
        }
    }

    @Test func draggingAnIconMovesIt() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, defaults in
            settings.pinnedApps = apps.map(\.stored)
            let model = DockModel(settings: settings)

            model.beginDrag(apps[2])
            #expect(model.dragging == apps[2].id)
            // The gap opens where the icon was.
            #expect(model.dropIndex == 3)

            model.placeDragged(apps[2], at: 1)
            #expect(model.dragging == nil)
            #expect(model.dropIndex == nil)
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[2].id, apps[0].id, apps[1].id])
            #expect(DockModel(settings: DockSettings(defaults: defaults)).pinned.map(\.id) == model.pinned.map(\.id))
        }
    }

    @Test func aCancelledDragChangesNothing() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = apps.map(\.stored)
            let model = DockModel(settings: settings)
            let before = model.pinned

            model.beginDrag(apps[1])
            model.cancelDrag()
            #expect(model.dragging == nil)
            #expect(model.dropIndex == nil)
            #expect(model.pinned == before)
        }
    }

    @Test func keepingARunningAppPinsItAtTheEnd() throws {
        let apps = try Self.systemApps()
        withScratchSettings { settings, _ in
            settings.pinnedApps = [apps[0].stored]
            let model = DockModel(settings: settings)
            model.keepInDock(apps[1])
            model.keepInDock(apps[1])
            #expect(model.pinned.map(\.id) == [DockItem.finder.id, apps[0].id, apps[1].id])
        }
    }
}

@Suite @MainActor struct DockStatsTests {
    @Test(arguments: [
        ("10Gbase-T", "10 Gb/s"), ("2500Base-T", "2.5 Gb/s"), ("1000baseT", "1 Gb/s"),
        ("5000Base-T", "5 Gb/s"), ("100baseTX", "100 Mb/s"),
    ])
    func linkSpeedIsReadFromTheMediaType(subtype: String, expected: String) {
        #expect(DockStats.linkSpeed(fromMediaSubtype: subtype) == expected)
    }

    @Test func anUnknownMediaTypeHasNoSpeed() {
        #expect(DockStats.linkSpeed(fromMediaSubtype: "autoselect") == nil)
        #expect(DockStats.linkSpeed(fromMediaSubtype: "") == nil)
    }

    @Test(arguments: [
        (0, "0 KB/s"), (340_000, "340 KB/s"), (999_400, "999 KB/s"),
        // Rounding up never spills into a fourth digit.
        (999_600, "1.0 MB/s"), (1_240_000, "1.2 MB/s"), (9_960_000, "10 MB/s"), (12_600_000, "13 MB/s"),
    ])
    func networkSpeedKeepsToThreeDigits(bytesPerSecond: Double, expected: String) {
        #expect(DockStats.speedText(bytesPerSecond) == expected)
    }
}

@Suite struct AppleDockTests {
    @Test func theUsersOwnSettingsAreRemembered() {
        #expect(AppleDock.settingsToSave(autohide: nil, delay: nil) == [:])
        #expect(AppleDock.settingsToSave(autohide: false, delay: nil) == ["autohide": false])
        #expect(AppleDock.settingsToSave(autohide: true, delay: 0.2) == ["autohide": true, "autohide-delay": 0.2])
    }

    @Test func aDockAlreadyHiddenIsNobodysSettings() {
        // Left that way by something that never put it back. Remembering it
        // would "restore" a Dock that never shows.
        #expect(AppleDock.isHiddenState(autohide: true, delay: 1000))
        #expect(AppleDock.settingsToSave(autohide: true, delay: 1000) == [:])
    }

    @Test func anOrdinaryHidingDockIsNotMistakenForIt() {
        #expect(!AppleDock.isHiddenState(autohide: true, delay: nil))
        #expect(!AppleDock.isHiddenState(autohide: true, delay: 0.5))
        #expect(!AppleDock.isHiddenState(autohide: false, delay: 1000))
        #expect(!AppleDock.isHiddenState(autohide: nil, delay: nil))
    }
}

@Suite @MainActor struct DockEdgeTests {
    private let upper = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
    private let lower = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let beside = CGRect(x: 1920, y: 0, width: 1920, height: 1080)

    private func atBottom(of frame: CGRect, _ x: CGFloat, _ y: CGFloat, screens: [CGRect]) -> Bool {
        DockAutoHide.isAtBottomEdge(of: frame, CGPoint(x: x, y: y), screens: screens)
    }

    @Test func theLowestRowsAreTheEdge() {
        let screens = [lower, beside]
        #expect(atBottom(of: lower, 900, 0, screens: screens))
        #expect(atBottom(of: lower, 900, 1, screens: screens))
        #expect(atBottom(of: lower, 900, 2, screens: screens))
        #expect(!atBottom(of: lower, 900, 3, screens: screens))
        #expect(!atBottom(of: lower, 900, 500, screens: screens))
    }

    @Test func theEdgeBelongsToTheDisplayThePointerIsOver() {
        let screens = [lower, beside]
        #expect(!atBottom(of: lower, 1920, 1, screens: screens))
        #expect(atBottom(of: beside, 1920, 1, screens: screens))
        #expect(!atBottom(of: beside, 1919, 1, screens: screens))
    }

    @Test func theTopRowOfADisplayUnderneathIsNotTheEdge() {
        let screens = [upper, lower]
        // The pointer in the lower display's top row — its menu bar — reports
        // that display's maxY, which is the upper one's minY.
        #expect(!atBottom(of: upper, 900, 1080, screens: screens))
        // The upper display's own lowest rows still count.
        #expect(atBottom(of: upper, 900, 1081, screens: screens))
        #expect(atBottom(of: upper, 900, 1082, screens: screens))
        // And the lower display's bottom is unaffected.
        #expect(atBottom(of: lower, 900, 0, screens: screens))
    }

    @Test func aDisplayUnderneathOnlyCountsWhereItIs() {
        // Underneath, but only below the left half.
        let narrow = CGRect(x: 0, y: 0, width: 960, height: 1080)
        #expect(!atBottom(of: upper, 400, 1080, screens: [upper, narrow]))
        #expect(atBottom(of: upper, 1500, 1080, screens: [upper, narrow]))
    }
}
