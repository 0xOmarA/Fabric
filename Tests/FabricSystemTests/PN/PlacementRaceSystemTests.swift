import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// History that a writer other than the long poll places (PN 1.7.3 "the one rule", 1.7.7; PN-S47; attacks R1-IC-01,
/// R1-B14) on the in-process `HostRig`: an event placed by back-pagination after an eviction is never a candidate.
@Suite(.scratchDirectory)
struct PlacementRaceSystemTests {
    /// The old room's history: longer than the join batch and one open timeline's page (`PageSize.visible`, 200), so the
    /// pages leave a page boundary inside it, the point at which eviction cuts (DC 16).
    static let history = 300

    /// PN-S47. The user paginates an old room's history back (300 messages sent before the user joined, behind the gap
    /// of the join's limited batch; the host's `paginate` line), and DC evicts a range of it (the host's `evict` line: a
    /// 1-byte budget, the newest 20 events kept, every room evictable, DC 16), while a notification gap fill pending in
    /// another room (30 messages while the app's `/sync`s were held, a mention among the twenty behind the reconnecting
    /// batch's gap, its `/messages` page held in flight by the server for 10 s of its clock, then whole a second later) waits. The user paginates
    /// the evicted range back again: none of the history gets a candidate (it lies below the horizon the eviction moved,
    /// PN 1.7.3); the other room's pending fill is never evicted, keeps its work, and once its page goes through it
    /// notifies its mention exactly once and its work ends.
    @Test func evictedAndRepaginatedHistoryNeverNotifies() async throws {
        try await HostRig.with(named: "s47-evict", timelineLimit: 10) { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .app)
            let key = catchUp.account.key
            let store = catchUp.store
            let old = try await catchUp.historyRoom(messages: Self.history, prefix: "old-s47")
            try await catchUp.owner.command("paginate", ["account": .string(key.rawValue), "room": .string(old.room.rawValue), "pages": 10])
            try await catchUp.settlePresented()
            let historyPlacedBefore = try store.placedCount(of: old.events)
            let other = try await catchUp.groupRooms(1)[0]
            RigAges.reportFromServerClock(rig.server)
            let night = try await RigNight.begin(catchUp, flush: other, rest: .awake)
            let offline = try await RigSends.send(perRoom: 30, rooms: [other], mentions: [0: 3], prefix: "other-s47", in: catchUp)
            let pacing = try BodyPacing(firstByte: .seconds(10), bytesPerSecond: 1_000_000)
            rig.server.pace(PlacementRaceRooms.pages, pacing, times: 1)
            try await night.end(after: .seconds(5), rest: .awake)
            let heldBody = try #require(rig.server.pacedBodies.first)
            let heldRoom = PlacementRaceRooms.pagedRoom(of: heldBody, on: rig.server)
            let otherPlacedBefore = try store.placedCount(of: offline.all)
            let fillPendingBefore = try !store.gapWork(in: other).isEmpty

            // Act
            let eviction = try await catchUp.owner.command(
                "evict", ["account": .string(key.rawValue), "budgetBytes": 1, "keptNewestEvents": 20, "everyRoom": true])
            try await rig.time.settle()
            let historyPlacedAfterEviction = try store.placedCount(of: old.events)
            let otherPlacedAfterEviction = try store.placedCount(of: offline.all)
            let fillPendingAfterEviction = try !store.gapWork(in: other).isEmpty
            let pages = try await catchUp.owner.command("paginate", ["account": .string(key.rawValue), "room": .string(old.room.rawValue), "pages": 10])
            try await catchUp.settlePresented()
            let historyPlacedAgain = try store.placedCount(of: old.events)
            try await rig.time.advance(by: pacing.duration(of: heldBody.size))
            try await catchUp.settlePresented()
            let mentionText = offline.texts[0][3]
            let mention = try catchUp.eventAdds(byText: [mentionText])[mentionText] ?? []

            // Assert
            #expect(historyPlacedBefore == Self.history)
            #expect(heldRoom == other.rawValue)
            #expect(fillPendingBefore)
            #expect(try eviction.decode(Int64.self, at: "chunks") > 0)
            #expect(historyPlacedAfterEviction < Self.history)
            #expect(otherPlacedAfterEviction == otherPlacedBefore)
            #expect(fillPendingAfterEviction)
            #expect(PlacementRaceRooms.anyDemandPlaced(pages))
            #expect(historyPlacedAgain > historyPlacedAfterEviction)
            #expect(try store.candidateCount(of: old.events) == 0)
            #expect(try store.placedCount(of: offline.all) == 30)
            #expect(try store.candidateCount(of: [offline.events[0][3]]) == 1)
            #expect(mention.identifiers.count == 1)
            #expect(try store.gapWork(in: other).isEmpty)
        }
    }
}

/// An old room's history the account's store has never held.
struct HistoryRoom: Sendable {
    /// The room.
    let room: RoomId
    /// Its messages, oldest first.
    let events: [EventId]
}

extension CatchUpRig {
    /// A plain room bob made with carol joined, in which bob sends `messages` messages (`BurstText.text(prefix, i)`)
    /// before inviting the account, whose other device then joins: the owner's join batch is limited, so the history
    /// lies behind its gap. Returns once the rig settled.
    func historyRoom(messages: Int, prefix: String) async throws -> HistoryRoom {
        let room = try await bob.createRoom(inviting: [carol.userId], encrypted: false)
        try await carol.join(room)
        let events = try await bob.send(burst: messages, prefix: prefix, in: room)
        try await bob.invite(account.user.userId, to: room)
        try await otherDevice.join(room)
        try await settlePresented()
        return HistoryRoom(room: room, events: events)
    }
}

/// Readings of PN-S47's held page.
enum PlacementRaceRooms {
    /// Every `GET` under `/rooms/`: the test holds the first one after the night, the other room's gap-fill page.
    static let pages = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")

    /// The room whose `/messages` page `body` of `server` was; absent when it was no page.
    static func pagedRoom(of body: PacedBody, on server: MemoryHomeserver) -> String? {
        let exchanges = server.exchanges
        guard body.exchange.position < exchanges.count else {
            return nil
        }
        return LargeCatchUpRooms.pagedRoom(of: exchanges[body.exchange.position].request)
    }

    /// Whether a `paginate` answer's demands placed any event.
    static func anyDemandPlaced(_ answer: JSONView) -> Bool {
        guard let demands = try? answer.member("demands").elements() else {
            return false
        }
        for demand in demands where ((try? demand.decode(Int64.self, at: "placed")) ?? 0) > 0 {
            return true
        }
        return false
    }
}
