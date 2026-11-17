import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The app's part of `EveryUpdateKeepsRowsOnTheirRows` (the owner's family of list faults made impossible to return):
/// the updates only the production window gives, through its own store, history requests and sync over the scripted
/// wire. In every frame while the change lands, the list keeps every row that was on screen where it was, rows in the
/// list, and every row view on its row.
///
/// A page of older messages lands far above the screen, its newest from another person than the first message below
/// it, so nothing below the page is noted again; and above a conversation shorter than its pane, which rests on its
/// bottom and keeps its rows where they were as the page fills the space above them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EveryUpdateKeepsRowsOnTheirRowsInTheApp {
    /// The conversation.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The sync path.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"
    /// The frames of the list while a change lands, against the rows on screen before it.
    @MainActor
    final class FrameLook {
        /// The window, laid out before each look.
        let window: NSWindow?
        /// The list.
        let timeline: TimelineViewController
        /// The rows on screen before, but for the one the change is about.
        let before: [TimelineRowID: (offset: CGFloat, height: CGFloat)]
        /// The rows that show the message the change is about, when it is one message.
        let counted: ((TimelineItem) -> Bool)?
        /// What went wrong, by frame.
        private(set) var frames: [[String]] = []

        /// Takes the rows on screen of `timeline` now, all but those `excluded` picks.
        init(_ window: NSWindow?, _ timeline: TimelineViewController, excluding excluded: (TimelineItem) -> Bool = { _ in false }, counting counted: ((TimelineItem) -> Bool)? = nil) {
            self.window = window
            self.timeline = timeline
            self.counted = counted
            window?.contentView?.layoutSubtreeIfNeeded()
            let ids = Set(timeline.displayed.filter(excluded).map(\.id))
            before = EveryUpdateKeepsRowsOnTheirRowsInTheApp.places(timeline).filter { !ids.contains($0.key) }
        }

        /// Looks at the list now: every row on screen before that is still in the list on screen where it was, the
        /// message once, rows in the list and every row view on its row.
        func look() {
            window?.contentView?.layoutSubtreeIfNeeded()
            let after = EveryUpdateKeepsRowsOnTheirRowsInTheApp.places(timeline)
            var faults: [String] = []
            if let counted {
                let shown = timeline.displayed.count(where: counted)
                if shown != 1 {
                    faults.append("the message showed \(shown) times")
                }
            }
            if timeline.table.numberOfRows == 0 {
                faults.append("the list had no row")
            }
            faults += EveryUpdateKeepsRowsOnTheirRowsInTheApp.misplaced(timeline)
            let shown = Set(timeline.displayed.map(\.id))
            faults += before.compactMap { row, place -> String? in
                guard let now = after[row] else {
                    // A row the change took out of the list (a day line the page's messages of that day now precede)
                    // is the change itself; one still in the list has left the screen.
                    return shown.contains(row) ? "\(row) left the screen" : nil
                }
                return abs(now.offset - place.offset) > 0.5 || abs(now.height - place.height) > 0.5 ? "\(row) from \(place.offset) to \(now.offset)" : nil
            }
            frames.append(faults)
        }

        /// The frames that went wrong, with their numbers.
        var faults: [String] {
            frames.enumerated().compactMap { number, faults in faults.isEmpty ? nil : "frame \(number): \(faults.prefix(3))" }
        }
    }

    /// The rows of `timeline` on screen, with each one's offset from the viewport's top and its height.
    static func places(_ timeline: TimelineViewController) -> [TimelineRowID: (offset: CGFloat, height: CGFloat)] {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let range = timeline.table.rows(in: viewport)
        var places: [TimelineRowID: (offset: CGFloat, height: CGFloat)] = [:]
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            let rect = timeline.table.rect(ofRow: index)
            places[timeline.displayed[index].id] = (rect.minY - viewport.minY, rect.height)
        }
        return places
    }

    /// The loaded row views of `timeline` that are not on their row.
    static func misplaced(_ timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("row view \(row) at \(view.frame.minY) on \(rect.minY)")
            }
        }
        return found
    }

    /// The room's `/messages`.
    nonisolated static let messagesPath = "/_matrix/client/v3/rooms/!room0:fabric.test/messages"

    /// `count` messages from Alice and Bob in turn, a minute apart from `start`, every third long; the first from Alice.
    static func turns(_ count: Int, from start: Int64, prefix: String) -> [SceneMessage] {
        (0..<count).map { index in
            var message = SceneMessage.text(
                "$\(prefix)\(index):fabric.test", in: room, body: index.isMultiple(of: 3) ? "\(index): \(TranscriptFootCompositionTests.rootBody)" : "\(prefix) \(index)",
                at: start + Int64(index) * 60_000)
            message.sender = index.isMultiple(of: 2) ? AppScene.alice : try! UserId("@bob:fabric.test")
            return message
        }
    }

    /// A page of `count` older messages ending an hour before `before`, newest first as `/messages` answers backwards,
    /// Bob's and Alice's in turn, the newest Bob's, reaching the room's start.
    static func olderPage(_ count: Int, before: Int64) -> String {
        let chunk = (0..<count).map { offset in
            let sender = offset.isMultiple(of: 2) ? "@bob:fabric.test" : "@alice:fabric.test"
            let body = offset.isMultiple(of: 3) ? "older \(offset): \(TranscriptFootCompositionTests.rootBody)" : "older \(offset)"
            return #"{"event_id":"$older\#(offset):fabric.test","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"\#(sender)","origin_server_ts":\#(before - 3_600_000 - Int64(offset) * 60_000),"content":{"msgtype":"m.text","body":"\#(body)"}}"#
        }
        return #"{"start":"p0","chunk":[\#(chunk.joined(separator: ","))]}"#
    }

    /// Where an older page lands against what shows.
    enum PagePlace: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Far above the screen: the conversation's live part is three screens and more, the list at its end.
        case above
        /// Above a conversation shorter than its pane.
        case short

        var testDescription: String { rawValue }
    }

    /// A page of older messages lands above what shows: in every frame until it shows, the rows on screen stay where
    /// they were. Above a short conversation the list asks for it itself (the wire holds the request until the test
    /// answers it); far above, where the list asks for nothing, the page is asked for as a scroll up would.
    @Test(arguments: PagePlace.allCases)
    func anOlderPageKeepsRowsOnTheirRows(_ place: PagePlace) async throws {
        // Arrange
        let start: Int64 = 1_700_000_000_000
        let other = SceneMessage.text("$other:fabric.test", in: try RoomId("!room1:fabric.test"), body: "elsewhere", at: start)
        let open = try await OpenWindow.launch(rooms: 2, extra: [other]) { scene, account in
            try await scene.sync(Self.turns(place == .above ? 60 : 3, from: start, prefix: "live"), in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s-page"}"#)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        if place == .short {
            await open.scene.transport.waitForRequests(1, .get, prefix: Self.messagesPath)
        } else {
            await open.scene.settle { timeline.displayed.last?.id == .item(.event(try! EventId("$live59:fabric.test"))) }
        }
        let frames = FrameLook(open.window.window, timeline, excluding: { if case .gap = $0.content { true } else { false } })
        let first = TimelineRowID.item(.event(try EventId("$older0:fabric.test")))
        let gap = try #require(try await RoomSettingsFollowCompositionTests.mainGaps(of: Self.room, in: open).first)
        let clip = timeline.scrollView.contentView.bounds
        let farAbove = timeline.table.numberOfRows > 0 && timeline.table.rect(ofRow: 0).maxY < clip.minY - clip.height

        // Act
        open.scene.transport.answerOnce(.get, Self.messagesPath, status: 200, body: Self.olderPage(30, before: start))
        if place == .above {
            _ = await open.session.surface.pagination.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))
        }
        await open.scene.settle {
            frames.look()
            return timeline.displayed.contains { $0.id == first } && timeline.gapRequestsInFlight == 0
        }
        frames.look()
        let faults = frames.faults
        await open.close()

        // Assert
        #expect(frames.before.count >= 3, "rows on screen before the page: \(frames.before.count)")
        #expect(farAbove == (place == .above), "the page lands more than a screen above what shows only far above")
        #expect(faults.isEmpty, "\(faults.prefix(4))")
    }
}
