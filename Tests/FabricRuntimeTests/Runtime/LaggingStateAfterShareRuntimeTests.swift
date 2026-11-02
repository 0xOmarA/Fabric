import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A member's join that only a room's timeline carries holds the next key share through the production composition
/// (DC 6.10; EI 1.17; spec "Sending an encrypted message event": the session is shared with every device of every
/// member): tuwunel can answer a long poll the join woke with a `state_after` taken before the join, which the stream
/// applies as the room's state. The share is then planned by the encryption service the runtime's `OwnerAssembly`
/// composed, over the room facts it reads, so a composition that encrypts to the member list the stream left stale,
/// which leaves the member who joined without the key, is seen.
@Suite(.scratchDirectory)
struct LaggingStateAfterShareRuntimeTests {
    /// The room.
    static let room = try! RoomId("!lagging:fabric.test")
    /// The member the account shares with.
    static let bob = try! UserId("@bob:fabric.test")
    /// Bob's only device.
    static let phone = try! DeviceId("BOBPHONE")
    /// The member who joins.
    static let guest = try! UserId("@guest:fabric.test")

    /// The account and Bob share the encrypted room and the next share is ready. The stream then delivers the guest's
    /// join in the room's timeline with a `state_after` that lacks it; the next share waits for the complete member
    /// list, which the room's state refresh reads again (the send waits for it), instead of sharing the key with Bob's
    /// phone alone.
    @Test func aJoinOnlyTheTimelineCarriesHoldsTheNextShareForTheMembers() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        try await launch.seed(rooms: [Self.room], peer: Self.bob, device: Self.phone)
        let before = try await Self.preparation(in: launch)

        // Act
        try await Self.streamGuestJoinOnlyInTheTimeline(through: launch)
        let after = try await Self.preparation(in: launch)
        await launch.quit()

        // Assert
        guard case .ready = before else {
            Issue.record("the share was not ready before the join: \(before)")
            return
        }
        #expect(after == .waiting(.membersIncomplete, recheck: .onStoreChange))
    }

    /// The same race for the history visibility, from `shared` to `joined` and back: the room's visibility is the
    /// argument's first value and the next share is ready; the stream delivers an `m.room.history_visibility` of the
    /// second value in the room's timeline with a `state_after` that lacks it. The next share waits for the room's state
    /// refresh instead of deciding with the old visibility whether invited members get the key, the visibility the
    /// runtime's room facts give the encryption service (`DataCoreRoomFacts`) is unknown until then, and those facts name
    /// the refresh the sync engine queues for the delta, which a history share waits for (EI 1.30).
    @Test(arguments: [("shared", "joined"), ("joined", "shared")])
    func aHistoryVisibilityOnlyTheTimelineCarriesHoldsTheNextShare(_ stored: String, _ changed: String) async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let account = try await unit.signIn()
        let launch = try await PolicyLaunch.start(unit, account: account)
        try await launch.seed(rooms: [Self.room], peer: Self.bob, device: Self.phone, visibility: stored)
        let before = try await Self.preparation(in: launch)
        let facts = DataCoreRoomFacts(account: await launch.owner.context.user)

        // Act
        try await Self.stream(
            #"{"event_id":"$visibility-changed","type":"m.room.history_visibility","state_key":"","sender":"\#(Self.bob.rawValue)","origin_server_ts":1700000000002,"content":{"history_visibility":"\#(changed)"}}"#,
            through: launch)
        let after = try await Self.preparation(in: launch)
        let visibility = try await launch.write { txn throws(StoreFailure) in try facts.historyVisibility(of: Self.room, in: txn) }
        let creator = IntentCreator(kinds: await launch.owner.owner.assembly.kinds)
        let refresh = try await launch.write { txn throws(StoreFailure) in
            try RefreshRoomStateKind.enqueue(Self.room, creator: creator, trace: TraceID.random(), in: &txn)
        }
        let pending = try await launch.write { txn throws(StoreFailure) in try facts.pendingStateRefresh(of: Self.room, in: txn) }
        await launch.quit()

        // Assert
        guard case .ready = before else {
            Issue.record("the share was not ready before the change: \(before)")
            return
        }
        #expect(after == .waiting(.membersIncomplete, recheck: .onStoreChange))
        #expect(visibility == .unknown(.partialData))
        #expect(pending == refresh)
    }

    /// What the runtime's encryption service prepares for the next send in the room, in one transaction of the owner's
    /// writer.
    private static func preparation(in launch: PolicyLaunch) async throws -> SharePreparation {
        let encryption = await launch.owner.owner.assembly.services.encryption
        return try await launch.write { txn throws(StoreFailure) in
            try encryption.prepareShares(room: Self.room, purpose: .roomEvent, send: IntentID.random(), in: &txn)
        }
    }

    /// Applies the stream's delta of the room: the guest's join in the timeline, a `state_after` without member events.
    private static func streamGuestJoinOnlyInTheTimeline(through launch: PolicyLaunch) async throws {
        try await stream(
            #"{"event_id":"$guest-lagging","type":"m.room.member","state_key":"\#(Self.guest.rawValue)","sender":"\#(Self.guest.rawValue)","origin_server_ts":1700000000002,"content":{"membership":"join"}}"#,
            through: launch)
    }

    /// Applies the stream's delta of the room: the state event `json` in the timeline, an empty `state_after`.
    private static func stream(_ json: String, through launch: PolicyLaunch) async throws {
        let me = await launch.owner.context.user
        let event = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(Self.room))
        let delta = RoomDelta(
            room: Self.room, section: .join, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [event], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}
