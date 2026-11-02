import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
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
    /// list, which the send fetches, instead of sharing the key with Bob's phone alone.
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
        let me = await launch.owner.context.user
        let json =
            #"{"event_id":"$guest-lagging","type":"m.room.member","state_key":"\#(Self.guest.rawValue)","sender":"\#(Self.guest.rawValue)","origin_server_ts":1700000000002,"content":{"membership":"join"}}"#
        let join = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(Self.room))
        let delta = RoomDelta(
            room: Self.room, section: .join, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [join], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: me)
        try await launch.write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }
}
