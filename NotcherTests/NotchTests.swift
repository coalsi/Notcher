//
//  NotchTests.swift
//  NotcherTests
//
//  The notch's sizes, shapes and pointer handling, what Music says is playing,
//  and the displays everything is laid out on.
//

import Foundation
import SwiftUI
import Testing

@Suite struct NotchSizeTests {
    @Test func aColumnIsTheSumOfItsRows() {
        #expect(NotchSize.medium.statBlockHeight(bar: false, footer: false) == 42)
        #expect(NotchSize.medium.statBlockHeight(bar: true, footer: true) == 62.5)
    }

    @Test(arguments: NotchSize.allCases)
    func optionalRowsAddHeight(size: NotchSize) {
        let plain = size.statBlockHeight(bar: false, footer: false)
        #expect(size.statBlockHeight(bar: true, footer: false) == plain + size.barRowHeight)
        #expect(size.statBlockHeight(bar: false, footer: true) == plain + size.footerRowHeight)
    }
}

@Suite struct CornerShapeTests {
    private let square = CGRect(x: 0, y: 0, width: 30, height: 30)

    @Test func onlyTheWedgeOutsideTheCurveIsFilled() {
        // View coordinates: the top left is the origin.
        let topLeft = CornerShape(corner: .topLeft).path(in: square)
        #expect(topLeft.contains(CGPoint(x: 1, y: 1)))
        #expect(!topLeft.contains(CGPoint(x: 20, y: 20)))

        let bottomRight = CornerShape(corner: .bottomRight).path(in: square)
        #expect(bottomRight.contains(CGPoint(x: 29, y: 29)))
        #expect(!bottomRight.contains(CGPoint(x: 10, y: 10)))
    }

    @Test(arguments: ScreenCorner.allCases)
    func theShapeStaysInsideItsSquare(corner: ScreenCorner) {
        let bounds = CornerShape(corner: corner).path(in: square).boundingRect
        #expect(square.insetBy(dx: -0.01, dy: -0.01).contains(bounds))
    }
}

@Suite struct ConcealRegionTests {
    @Test func thePointerPinnedToTheTopOfTheScreenStillCounts() {
        // Screen coordinates: y runs upward, and the top row reports maxY.
        let notch = ConcealRegion.rect(CGRect(x: 100, y: 1380, width: 400, height: 60))
        #expect(notch.contains(CGPoint(x: 300, y: 1440)))
        #expect(notch.contains(CGPoint(x: 500, y: 1400)))
        #expect(!notch.contains(CGPoint(x: 300, y: 1441)))
        #expect(!notch.contains(CGPoint(x: 99, y: 1400)))
    }

    @Test func aCornerHidesThePointerOnlyOutsideItsCurve() {
        let frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        let bottomLeft = ConcealRegion.cornerWedge(frame: frame, corner: .bottomLeft)
        #expect(bottomLeft.contains(CGPoint(x: 1, y: 1)))
        #expect(!bottomLeft.contains(CGPoint(x: 20, y: 20)))

        let top = CGRect(x: 0, y: 1410, width: 30, height: 30)
        let topLeft = ConcealRegion.cornerWedge(frame: top, corner: .topLeft)
        #expect(topLeft.contains(CGPoint(x: 0, y: 1440)))
        #expect(!topLeft.contains(CGPoint(x: 25, y: 1415)))
    }
}

@Suite @MainActor struct NotchInteractionTests {
    private func makeInteraction() -> (NotchInteraction, performed: () -> [String]) {
        final class Record { var ids: [String] = [] }
        let record = Record()
        let interaction = NotchInteraction()
        interaction.perform = { record.ids.append($0) }
        interaction.setControls([
            NotchControlFrame(id: "memory/job:1", kind: .area, rect: CGRect(x: 0, y: 0, width: 60, height: 60)),
            NotchControlFrame(id: "memory/stop:1", kind: .confirmButton, rect: CGRect(x: 0, y: 40, width: 25, height: 12)),
            NotchControlFrame(id: "memory/open:1", kind: .button, rect: CGRect(x: 30, y: 40, width: 25, height: 12)),
        ])
        return (interaction, { record.ids })
    }

    @Test func aButtonWinsOverTheAreaItSitsIn() {
        let (interaction, _) = makeInteraction()
        #expect(interaction.control(at: CGPoint(x: 5, y: 45))?.id == "memory/stop:1")
        #expect(interaction.control(at: CGPoint(x: 5, y: 5))?.id == "memory/job:1")
        #expect(interaction.control(at: CGPoint(x: 100, y: 5)) == nil)
    }

    @Test func stopNeedsASecondClick() {
        let (interaction, performed) = makeInteraction()
        let stop = CGPoint(x: 5, y: 45)

        interaction.click(at: stop)
        #expect(interaction.armed == "memory/stop:1")
        #expect(performed().isEmpty)

        interaction.click(at: stop)
        #expect(interaction.armed == nil)
        #expect(performed() == ["memory/stop:1"])
    }

    @Test func anOrdinaryButtonActsAtOnceAndDisarmsStop() {
        let (interaction, performed) = makeInteraction()
        interaction.click(at: CGPoint(x: 5, y: 45))
        interaction.click(at: CGPoint(x: 35, y: 45))
        #expect(performed() == ["memory/open:1"])
        #expect(interaction.armed == nil)
    }

    @Test func clickingTheAreaDoesNothing() {
        let (interaction, performed) = makeInteraction()
        interaction.click(at: CGPoint(x: 5, y: 5))
        #expect(performed().isEmpty)
        #expect(interaction.armed == nil)
    }

    @Test func aControlThatGoesAwayIsNoLongerArmedOrHovered() {
        let (interaction, _) = makeInteraction()
        interaction.click(at: CGPoint(x: 5, y: 45))
        interaction.setHovered("memory/stop:1")

        // The job ended; its controls went with it.
        interaction.setControls([])
        #expect(interaction.armed == nil)
        #expect(interaction.hovered == nil)
    }
}

@Suite @MainActor struct NowPlayingTests {
    private func reply(_ fields: String...) -> String { fields.joined(separator: "\u{1F}") }

    @Test func aPlayingTrackIsRead() throws {
        let track = try #require(NowPlaying.parseTrack(reply("Song, Pt. 2 | Live", "Artist", "Album", "Playing")))
        #expect(track.title == "Song, Pt. 2 | Live")
        #expect(track.artist == "Artist")
        #expect(track.album == "Album")
        #expect(track.playing)
    }

    @Test func missingFieldsAreNilNotEmpty() throws {
        let track = try #require(NowPlaying.parseTrack(reply("Song", "", "", "Paused")))
        #expect(track.artist == nil)
        #expect(track.album == nil)
        #expect(!track.playing)
    }

    @Test func nothingLoadedIsNoTrack() {
        #expect(NowPlaying.parseTrack("") == nil)
        #expect(NowPlaying.parseTrack(reply("", "", "", "Stopped")) == nil)
        #expect(NowPlaying.parseTrack(reply("Song", "Artist")) == nil)
    }
}

@Suite struct DisplayTopologyTests {
    private let left = DisplaySnapshot(id: 1, key: "left", name: "Left", frame: CGRect(x: 0, y: 0, width: 3440, height: 1440))
    private let right = DisplaySnapshot(id: 2, key: "right", name: "Right", frame: CGRect(x: 3440, y: 0, width: 3440, height: 1440))

    @Test func aPointIsOnTheDisplayThatHoldsIt() {
        let topology = DisplayTopology(displays: [left, right])
        #expect(topology.display(containing: CGPoint(x: 100, y: 700))?.key == "left")
        #expect(topology.display(containing: CGPoint(x: 3440, y: 700))?.key == "right")
        #expect(topology.display(containing: CGPoint(x: 9000, y: 700)) == nil)
    }

    @Test func aClickInTheTopRowStillFindsItsDisplay() {
        let topology = DisplayTopology(displays: [left, right])
        // The menu bar's top row reports y equal to the frame's upper edge.
        #expect(topology.display(containing: CGPoint(x: 5000, y: 1440))?.key == "right")
        #expect(topology.display(containing: CGPoint(x: 100, y: 1440))?.key == "left")
    }

    @Test func displaysAreFoundByKeyAndId() {
        let topology = DisplayTopology(displays: [left, right])
        #expect(topology.display(key: "right") == right)
        #expect(topology.display(id: 1) == left)
        #expect(topology.display(key: "gone") == nil)
        #expect(!topology.isEmpty)
        #expect(DisplayTopology.empty.isEmpty)
        #expect(DisplayTopology.empty.summary == "no displays")
    }
}

@Suite @MainActor struct CommandLineTests {
    @Test func exportingNeedsADirectory() {
        #expect(ScreenshotExporter.directory(in: ["Notcher", "--export-screenshots", "/tmp/shots"])?.path == "/tmp/shots")
        #expect(ScreenshotExporter.directory(in: ["Notcher", "--export-screenshots"]) == nil)
        #expect(ScreenshotExporter.directory(in: ["Notcher"]) == nil)
    }
}
