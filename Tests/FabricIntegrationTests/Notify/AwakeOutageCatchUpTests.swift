import CryptoKit
import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// How the ledger classifies the events of one sync response by its observation window and each event's reported age
/// (PN 1.3.4, 1.7.5; PN-S5, PN-S43), in process on `PosterFixture`: one live sync segment placed through DC's
/// `TimelineMerge` with the window the test gives, the decisions read from the ledger's own rows. The wiring of a real
/// outage, its window measured by the owner's clocks and its ages by the server's, is `CatchUpRigTests`.
@Suite(.scratchDirectory, .scenarioAudit)
struct AwakeOutageCatchUpTests {
    /// The room.
    static let room = try! RoomId("!outage:example.org")
    /// The sender.
    static let bob = try! UserId("@bob:example.org")
    /// The third member, so the room is a group room.
    static let carol = try! UserId("@carol:example.org")

    /// PN-S43 (handover): a response whose window is 5 s (the receipt the previous owner stored with the position, a
    /// handover or a crash taken over at once) places every one of its 5 messages live and shows each individually,
    /// whatever age the server reports (300 s each) and also when it reports none: the window alone proves they waited
    /// at most 5 s.
    @Test(arguments: ReportedAges.allCases)
    func shortWindowPlacesEveryMessageLiveWhateverItsAge(_ ages: ReportedAges) async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob, Self.carol])
        let events = (0..<5).map { OutageEvent(id: "$short\($0)", body: "short \($0)", age: ages.age(.seconds(300))) }

        // Act
        try await OutageSegment.place(events, in: Self.room, window: .continuous(span: .seconds(5)), on: fixture)
        let candidates = try await fixture.candidates(Self.room)
        let shown = try await fixture.presented().filter { $0.row.lane != .ringing }

        // Assert
        #expect(candidates.map(\.arrival) == [ArrivalClass](repeating: .live, count: 5))
        #expect(candidates.map(\.state) == [CandidateState](repeating: .shown(.individual), count: 5))
        #expect(shown.count == 5)
        await fixture.release()
    }

    /// PN-S5 in process: a response after a 240 s outage carries 20 messages sent 11 s apart (ages 240 s less 11 s per
    /// message). With ages reported, exactly the 9 messages under 120 s old are live and shown, and the 11 older ones
    /// are catch-up, at most 3 of them shown and the rest summarised; with no ages, nothing proves a message young, all
    /// 20 are catch-up and at most 3 are shown. Every message has one candidate, shown or summarised.
    @Test(arguments: ReportedAges.allCases)
    func outageWindowClassifiesEachMessageByItsReportedAge(_ ages: ReportedAges) async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob, Self.carol])
        let events = (0..<20).map { index in
            OutageEvent(id: "$outage\(index)", body: "outage \(index)", age: ages.age(.seconds(240 - 11 * Int64(index))))
        }

        // Act
        try await OutageSegment.place(events, in: Self.room, window: .continuous(span: .seconds(240)), on: fixture)
        let candidates = try await fixture.candidates(Self.room)
        let live = candidates.filter { $0.arrival == .live }
        let caughtUp = candidates.filter { $0.arrival == .catchUp }
        let liveShownIndividually = live.allSatisfy { $0.state == .shown(.individual) }
        let caughtUpAtMostThree = caughtUp.filter { $0.state == .shown(.individual) }.count <= 3
        let caughtUpDecided = caughtUp.allSatisfy { $0.state == .shown(.individual) || $0.state == .summarised }

        // Assert
        #expect(candidates.count == 20)
        #expect(live.count == ages.liveOfTwenty)
        #expect(liveShownIndividually)
        #expect(caughtUpAtMostThree)
        #expect(caughtUpDecided)
        await fixture.release()
    }
}

/// Whether the server reports `unsigned.age`.
enum ReportedAges: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Every event carries its age.
    case reported
    /// No event carries one, as a minimal server may send them.
    case omitted

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The age an event carries when it waited `waited`.
    func age(_ waited: Duration) -> Duration? {
        switch self {
        case .reported: waited
        case .omitted: nil
        }
    }

    /// How many of PN-S5's 20 messages are live.
    var liveOfTwenty: Int {
        switch self {
        case .reported: 9
        case .omitted: 0
        }
    }
}

/// One message of a test's response: its ID, body and reported age (none when the server leaves it out).
struct OutageEvent: Sendable {
    /// The ID.
    let id: String
    /// The body.
    let body: String
    /// `unsigned.age`, absent when not reported.
    let age: Duration?
}

/// One live sync segment with the window a test gives.
enum OutageSegment {
    /// Places `events` from bob at `room`'s live end in a final segment of an incremental response observed over
    /// `window`, as DC's writers do.
    static func place(_ events: [OutageEvent], in room: RoomId, window: ObservationWindow, on fixture: PosterFixture) async throws {
        let origin = CommitOrigin.syncBatch(
            .random(), .incremental(window), .final(index: 0), position: try SyncPositionDigest(bytes: Array(SHA256.hash(data: Data("outage".utf8)))))
        let batchEvents = try events.map(batchEvent)
        let edges = SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s0"), epoch: 1)
        let batch = try ServerOrderedBatch(room: room, events: batchEvents, arrival: .liveSync, edges: .sync(edges))
        try await fixture.write(origin) { txn throws(StoreFailure) in
            let evidence = ContinuityEvidence.ofSync(edges, eventCount: batchEvents.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
            switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
            case .applied: return
            case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
            }
        }
    }

    /// The batch form of `event`, with `unsigned.age` only when it is reported.
    private static func batchEvent(_ event: OutageEvent) throws -> BatchEvent {
        var members = [
            JSONObject.Member(key: "event_id", value: .string(event.id)), JSONObject.Member(key: "type", value: "m.room.message"),
            JSONObject.Member(key: "sender", value: .string(AwakeOutageCatchUpTests.bob.rawValue)),
            JSONObject.Member(key: "origin_server_ts", value: 1_700_000_000_000),
            JSONObject.Member(key: "content", value: ["msgtype": "m.text", "body": .string(event.body)]),
        ]
        if let age = event.age {
            members.append(JSONObject.Member(key: "unsigned", value: ["age": .number(JSONNumber(age.components.seconds * 1_000))]))
        }
        return BatchEvent(
            id: try EventId(event.id), sender: AwakeOutageCatchUpTests.bob, type: try EventType("m.room.message"), category: .message,
            originTimestamp: ServerInstant(milliseconds: 1_700_000_000_000), decode: .valid, raw: JSONValue.object(JSONObject(members: members)).encoded())
    }
}
