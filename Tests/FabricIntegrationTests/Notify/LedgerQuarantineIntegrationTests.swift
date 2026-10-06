import FabricCore
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// DC's quarantine and notification gap fill with PN's ledger reading the result (DC 6.9, 7.3, 7.4; PN 1.7.7;
/// attacks R3-INTEGRITY-01, -03, -04), against tuwunel through the fault proxy. tuwunel is the oracle of each
/// room's order (`/messages`).
@Suite(.serialized, .scratchDirectory)
struct LedgerQuarantineIntegrationTests {
    /// R3-INTEGRITY-01: one room's quarantined delta is limited (30 events with Bob's mention among the first, a
    /// timeline limit of 10) and another's is not (3 events, the mention last). The ledger gives each quarantine gap
    /// its work, the fills run before any later batch for the room, and place every event the server sent, once, in
    /// `/messages` order; every placed event has exactly one candidate, and each mention notifies exactly once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func quarantineGapFillBeforeNextBatchPlacesEveryEvent() async throws {
        try await LedgerHistoryFixture.with(suite: "w72-quarantine-fill") { fixture in
            // Arrange
            let limitedRoom = try await fixture.sharedRoom(name: "limited")
            let shortRoom = try await fixture.sharedRoom(name: "short")
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(2, prefix: "limited before", in: limitedRoom)
            let limitedMention = try await fixture.bobMentionsAlice(in: limitedRoom)
            try await fixture.bobSends(27, prefix: "limited after", in: limitedRoom)
            try await fixture.bobSends(2, prefix: "short", in: shortRoom)
            let shortMention = try await fixture.bobMentionsAlice(in: shortRoom)
            await fixture.syncer.failRooms([limitedRoom, shortRoom])
            let quarantined = try await fixture.syncer.sync(limit: 10)
            await fixture.syncer.failRooms([])
            let work = try await fixture.gapWork()

            // Act
            try await fixture.settleGapFills()
            var stored: [RoomId: [String]] = [:]
            var server: [RoomId: [String]] = [:]
            var candidates: [RoomId: [String: [CandidateState]]] = [:]
            var presented: [RoomId: [String]] = [:]
            for room in [limitedRoom, shortRoom] {
                stored[room] = try await fixture.storedOrder(of: room).mainEvents
                server[room] = try await fixture.serverOrder(of: room)
                candidates[room] = try await fixture.candidates(of: room)
                presented[room] = try await fixture.presentedEvents(of: room)
            }
            let leftover = try await fixture.gapWork()

            // Assert
            #expect(quarantined.limited[limitedRoom] == .limited)
            #expect(quarantined.limited[shortRoom].map { $0 != .limited } == true)
            #expect(work.count == 2)
            #expect(leftover.isEmpty)
            for (room, mention) in [(limitedRoom, limitedMention), (shortRoom, shortMention)] {
                let placed = stored[room] ?? []
                #expect(placed == server[room])
                #expect(Set(placed).count == placed.count)
                let byEvent = candidates[room] ?? [:]
                #expect(byEvent.values.allSatisfy { $0.count == 1 }, "\(byEvent)")
                #expect(byEvent[mention.rawValue]?.count == 1)
                #expect(byEvent[mention.rawValue]?.first?.isVisible == true, "\(String(describing: byEvent[mention.rawValue]))")
                #expect((presented[room] ?? []).filter { $0 == mention.rawValue }.count <= 1)
            }
            #expect((candidates[limitedRoom] ?? [:]).count == 30)
            #expect((candidates[shortRoom] ?? [:]).count == 3)
        }
    }

    /// R3-INTEGRITY-03: the quarantined delta carries the `m.read` receipt of Alice's second device on Bob's last
    /// event, a mention; the residue applies it at once, so when the gap fill places the events, none is presented and
    /// the counts are zero.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func readElsewhereInsideQuarantinedDeltaNotNotified() async throws {
        try await LedgerHistoryFixture.with(suite: "w72-read-elsewhere") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "read elsewhere")
            try await fixture.syncer.sync(limit: 50)
            let messages = try await fixture.bobSends(4, prefix: "read elsewhere", in: room)
            let mention = try await fixture.bobMentionsAlice(in: room)
            try await fixture.readElsewhere(mention, in: room)
            await fixture.syncer.failRooms([room])
            try await fixture.syncer.sync(limit: 50)
            await fixture.syncer.failRooms([])

            // Act
            try await fixture.settleGapFills()
            let stored = try await fixture.storedOrder(of: room).mainEvents
            let candidates = try await fixture.candidates(of: room)
            let presented = try await fixture.presentedEvents(of: room)
            let counts = try await fixture.counts(of: room)

            // Assert
            #expect(Array(stored.suffix(5)) == (messages + [mention]).map(\.rawValue))
            #expect(presented.isEmpty)
            #expect(candidates.values.flatMap(\.self).allSatisfy { !$0.isVisible }, "\(candidates)")
            #expect(counts == [0, 0])
        }
    }

    /// R3-INTEGRITY-04: a later limited batch coalesces with a quarantine gap while the gap's fill is queued, and in a
    /// second room while a page of the fill is in flight (the proxy holds its `/messages` answer). Each gap keeps its
    /// ID, its one work row keeps its intent, that one fill completes the room, and no work row is stranded.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func coalescingWhileGapFillQueuedOrInFlightKeepsOneFill() async throws {
        try await LedgerHistoryFixture.with(suite: "w72-coalescing") { fixture in
            // Arrange
            let queued = try await fixture.sharedRoom(name: "queued")
            let inFlight = try await fixture.sharedRoom(name: "in flight")
            try await fixture.syncer.sync(limit: 50)
            try await fixture.bobSends(4, prefix: "quarantined", in: queued)
            try await fixture.bobSends(4, prefix: "quarantined", in: inFlight)
            await fixture.syncer.failRooms([queued, inFlight])
            try await fixture.syncer.sync(limit: 50)
            await fixture.syncer.failRooms([])
            try await fixture.runWorkJob()
            let queuedWork = try await fixture.gapWork(of: queued)
            let inFlightWork = try await fixture.gapWork(of: inFlight)
            let queuedGap = try #require(try await fixture.storedOrder(of: queued).mainGaps.last.flatMap(GapIDs.parse))
            let inFlightGap = try #require(try await fixture.storedOrder(of: inFlight).mainGaps.last.flatMap(GapIDs.parse))

            // Act
            try await fixture.bobSends(20, prefix: "later", in: queued)
            try await fixture.syncer.sync(limit: 5)
            let queuedCoalesced = try await fixture.storedOrder(of: queued)
            let queuedAfter = try await fixture.gapWork(of: queued)
            try await fixture.net.proxy.addRule(Self.messages(of: inFlight), .hold(name: "page", until: .release), times: 1)
            let running = fixture.startIntents()
            try await eventually("a page is held") { try await fixture.net.proxy.pending().holds.contains("page") }
            try await fixture.bobSends(20, prefix: "later", in: inFlight)
            try await fixture.syncer.sync(limit: 5)
            let inFlightCoalesced = try await fixture.storedOrder(of: inFlight)
            let inFlightAfter = try await fixture.gapWork(of: inFlight)
            _ = try await fixture.net.proxy.release(name: "page")
            var outcomes: [IntentOutcome] = []
            for row in queuedWork + inFlightWork {
                outcomes.append(await running.outcome(of: row.intent))
            }
            await running.stop()
            let queuedFilled = try await fixture.storedOrder(of: queued)
            let inFlightFilled = try await fixture.storedOrder(of: inFlight)
            let queuedServer = try await fixture.serverOrder(of: queued)
            let inFlightServer = try await fixture.serverOrder(of: inFlight)
            let leftover = try await fixture.gapWork()
            let liveFills = try await fixture.liveGapFills()

            // Assert
            #expect(queuedWork.map(\.gap) == [queuedGap])
            #expect(inFlightWork.map(\.gap) == [inFlightGap])
            #expect(queuedCoalesced.mainGaps.compactMap(GapIDs.parse).suffix(1) == [queuedGap])
            #expect(inFlightCoalesced.mainGaps.compactMap(GapIDs.parse).suffix(1) == [inFlightGap])
            #expect(queuedAfter.map(\.intent) == queuedWork.map(\.intent))
            #expect(queuedAfter.map(\.gap) == [queuedGap])
            #expect(inFlightAfter.map(\.intent) == inFlightWork.map(\.intent))
            #expect(inFlightAfter.map(\.gap) == [inFlightGap])
            #expect(outcomes.allSatisfy { $0 == .succeeded || $0 == .removed }, "\(outcomes)")
            #expect(queuedFilled.mainEvents == queuedServer)
            #expect(inFlightFilled.mainEvents == inFlightServer)
            #expect(queuedFilled.interiorGaps.isEmpty)
            #expect(inFlightFilled.interiorGaps.isEmpty)
            #expect(leftover.isEmpty)
            #expect(liveFills.isEmpty)
        }
    }

    /// The `/messages` requests of `room`, with its ID's `!` and `:` raw or percent-encoded.
    static func messages(of room: RoomId) -> ProxyMatch {
        let escaped = NSRegularExpression.escapedPattern(for: room.rawValue).replacingOccurrences(of: ":", with: "(?:[:]|%3A)")
            .replacingOccurrences(of: "!", with: "(?:!|%21)")
        return ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/" + escaped + "/messages$")
    }
}
