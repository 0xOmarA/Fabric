import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
@testable import FabricSync
@testable import FabricUI
import Foundation
import Testing

/// A name and a picture that arrive late change only the words and the picture of their own rows (owner reports
/// 2026-11-17: some people showed as their Matrix ID with the generated picture until their member event was known).
/// Bob is not among the members this Mac loaded, so his rows read "@bob:example.org"; then a page brings his member
/// event, as scrolling back or opening a link does. Frame by frame, every row on screen keeps its height and its place,
/// and every row other than Bob's keeps its view, its configuration and its pixels.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LateSenderNameTests {
    /// The room.
    nonisolated static let room = try! RoomId("!late:example.org")

    /// Bob's rows change from his Matrix ID to "Bob Builder" and his picture, and nothing on screen moves or grows.
    @Test func aLateNameAndPictureChangeOnlyTheirRowsWordsAndPicture() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Late", members: [ListsStore.alice])
        let bob = ListsStore.bob
        let start: Int64 = 1_700_000_100_000 + 60 * 1_000
        try await store.sync(
            TimelineWorkTests.messages(56, in: Self.room) + [
                ListsMessage("$bob-1", in: Self.room, from: bob, body: "first from Bob", at: start),
                ListsMessage("$alice-1", in: Self.room, from: ListsStore.alice, body: "between", at: start + 1_000),
                ListsMessage("$bob-2", in: Self.room, from: bob, body: "second from Bob", at: start + 2_000),
            ])
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        await window.run { !window.timeline.displayed.isEmpty }
        _ = await window.settle(model)
        let probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)
        let bobs: Set<TimelineRowID> = Set(window.timeline.displayed.filter { $0.shownEvent?.rawValue.hasPrefix("$bob-") == true }.map(\.id))
        let before = Self.headers(of: bob, in: window)
        let onScreen = Set(window.visibleOffsets().keys)

        // Act
        let readsBefore = model.statistics.readsStarted
        try await store.seeMember(
            #"{"membership":"join","displayname":"Bob Builder","avatar_url":"\#(Self.photo)"}"#, of: bob, in: Self.room, at: start - 30_000)
        var findings: [String] = []
        var shot = probe.shot()
        var places = window.visibleOffsets()
        var frames = 0
        for _ in 0..<80 {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            // Settled once the window has read the commit with nothing left to apply (whatever it shows: a list that
            // never shows the name ends here too, and fails below).
            if window.scheduler.state == .paused, model.statistics.readsStarted > readsBefore {
                break
            }
            await window.frames.untilRunning()
            window.frames.refresh()
            window.layout()
            frames += 1
            let next = probe.shot()
            let nextPlaces = window.visibleOffsets()
            findings += probe.changes(from: shot, to: next, exempt: bobs).map { "frame \(frames): \($0)" }
            for (row, place) in places {
                guard let now = nextPlaces[row] else {
                    findings.append("frame \(frames): \(row) left the screen")
                    continue
                }
                if abs(now.offset - place.offset) >= 0.5 || abs(now.height - place.height) >= 0.5 {
                    findings.append("frame \(frames): \(row) moved from \(place.offset) (\(place.height) high) to \(now.offset) (\(now.height) high)")
                }
            }
            shot = next
            places = nextPlaces
        }
        let after = Self.headers(of: bob, in: window)
        window.close()
        await store.release()

        // Assert
        #expect(before.map(\.label) == [.userId(bob), .userId(bob)])
        #expect(before.map(\.picture) == [nil, nil])
        #expect(bobs.isSubset(of: onScreen), "Bob's rows are on screen")
        #expect(after.map(\.label) == [.named(UserText("Bob Builder")), .named(UserText("Bob Builder"))])
        #expect(after.map(\.picture) == [Self.photo, Self.photo])
        #expect(frames > 0)
        #expect(findings.isEmpty, "\(findings)")
    }

    /// Bob's picture.
    nonisolated static let photo = "mxc:" + "//example.org/bob"

    /// The name and picture each of `user`'s message rows shows, in order.
    static func headers(of user: UserId, in window: TimelineWindow) -> [(label: SenderLabel, picture: String?)] {
        window.timeline.displayed.compactMap { row in
            guard case .message(let message) = row.content, message.header.sender == user else {
                return nil
            }
            return (message.header.senderLabel, message.header.senderAvatar?.rawValue)
        }
    }
}

extension ListsStore {
    /// Stores `content` as `user`'s member event in `room` sent at `timestamp`, as the `state` of a page of history
    /// carries it (`FetchedEventSettlement`): display knowledge, never the room's current members.
    @concurrent
    func seeMember(_ content: String, of user: UserId, in room: RoomId, at timestamp: Int64) async throws {
        let member = ListsMessage("$member-\(timestamp)", in: room, from: user, type: "m.room.member", content: content, at: timestamp, stateKey: user.rawValue)
        let received = ReceivedEvent(event: try ListsStore.event(member.json, in: room))
        let settlement = FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads())
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try settlement.storeUnplaced(ReceivedRoomEvents([], room: room, wireOrder: .oldestFirst, arrival: .pagination), members: [received], in: &txn)
        }
    }
}
