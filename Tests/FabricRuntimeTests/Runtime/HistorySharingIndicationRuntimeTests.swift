import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The room fact that says whether a room's encrypted messages may be shared with new members agrees with the
/// `shared_history` flag of the outbound session the production composition creates for the room's next send (EI 1.30,
/// S5; spec "Shareable encryption sessions": clients SHOULD show an indication that messages may be shared with future
/// members; the A82 repair R200). The session is created by the encryption service the runtime's `OwnerAssembly`
/// composed, and the fact is DC's `RoomFacts.historySharing`, both read in the same store, so a fact or a session flag
/// that applies a rule of its own is seen.
@Suite(.scratchDirectory)
struct HistorySharingIndicationRuntimeTests {
    /// The member whose device every session is shared with.
    static let carol = try! UserId("@carol:fabric.test")
    /// Carol's only device.
    static let carolPhone = try! DeviceId("CAROLPHONE")
    /// One encrypted room per history visibility.
    static let rooms: [IndicationRoom] = [
        IndicationRoom(room: try! RoomId("!shared:fabric.test"), visibility: "shared"),
        IndicationRoom(room: try! RoomId("!world:fabric.test"), visibility: "world_readable"),
        IndicationRoom(room: try! RoomId("!joined:fabric.test"), visibility: "joined"),
        IndicationRoom(room: try! RoomId("!invited:fabric.test"), visibility: "invited"),
    ]

    /// After a send's share in each visibility, the room's outbound session is `shared` exactly where the fact says
    /// `sharedWithNewMembers`: `shared` and `world_readable` share, `joined` and `invited` do not. A synced change of the
    /// shared room to `joined` makes the fact `notShared` and the next send's session (the rotated one) not shared.
    @Test func indicationAgreesWithTheOutboundSessionFlag() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        let first = try #require(Self.rooms.first)
        try await launch.seed(rooms: [first.room], peer: Self.carol, device: Self.carolPhone, visibility: first.visibility)
        for room in Self.rooms.dropFirst() {
            try await Self.join(room.room, visibility: room.visibility, on: launch)
        }

        // Act
        var readings: [IndicationReading] = []
        for room in Self.rooms {
            _ = try await launch.prepare(room.room)
            readings.append(try await Self.reading(of: room.room, on: launch))
        }
        try await Self.change(first.room, to: "joined", on: launch)
        let factAfterTheChange = try await Self.reading(of: first.room, on: launch).fact
        _ = try await launch.prepare(first.room)
        let afterTheChange = try await Self.reading(of: first.room, on: launch)
        await launch.quit()

        // Assert
        #expect(
            readings == [
                IndicationReading(session: .shared, fact: .sharedWithNewMembers), IndicationReading(session: .shared, fact: .sharedWithNewMembers),
                IndicationReading(session: .notShared, fact: .notShared), IndicationReading(session: .notShared, fact: .notShared),
            ])
        #expect(factAfterTheChange == .notShared)
        #expect(afterTheChange == IndicationReading(session: .notShared, fact: .notShared))
    }

    /// Applies the account's join of `room` with carol, encrypted, under `visibility`, as the stream delivers it.
    private static func join(_ room: RoomId, visibility: String, on launch: PolicyLaunch) async throws {
        let me = await launch.owner.context.user
        let delta = try PolicyLaunch.joined(room, members: [me, carol], creator: carol, visibility: visibility)
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Applies a new `m.room.history_visibility` of `room`, `visibility`, as a synced state delta.
    private static func change(_ room: RoomId, to visibility: String, on launch: PolicyLaunch) async throws {
        let me = await launch.owner.context.user
        let json =
            #"{"event_id":"$visibility-change","type":"m.room.history_visibility","state_key":"","sender":"\#(carol.rawValue)","origin_server_ts":1700000000100,"content":{"history_visibility":"\#(visibility)"}}"#
        let event = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [event]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// The flag of `room`'s outbound session and the room's fact, read in one snapshot.
    private static func reading(of room: RoomId, on launch: PolicyLaunch) async throws -> IndicationReading {
        let me = await launch.owner.context.user
        return try await launch.owner.readers.read { snapshot throws(StoreFailure) -> IndicationReading in
            let fact = try RoomFacts(account: me).historySharing(of: room, in: snapshot)
            guard case .interned(let nid) = try snapshot.lookup(room), case .found(let session) = try OutboundMegolmStore.session(for: nid, in: snapshot)
            else {
                return IndicationReading(session: nil, fact: fact)
            }
            return IndicationReading(session: session.sharedHistory, fact: fact)
        }.value
    }
}

/// One room of the table and the history visibility it is created with.
struct IndicationRoom: Sendable {
    /// The room.
    let room: RoomId
    /// Its `m.room.history_visibility`.
    let visibility: String
}

/// A room's outbound-session flag (absent while it has no session) and its history-sharing fact.
struct IndicationReading: Sendable, Equatable {
    /// The outbound session's `shared_history`.
    let session: SharedHistory?
    /// The room's fact.
    let fact: HistorySharingDisplay
}
