import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The own invite-to-join transitions EI's history bundles wait for (EI 1.30; spec "Receiving a key bundle event"; the
/// W6.1 repair A81): the sync applier and the join intent's recording report a join that accepts an invite, with the
/// invite's sender and the server's time, in the transaction that applies the join, so the inviter's bundle that
/// arrived first becomes importable and one that arrives later finds the recorded join. A join that accepted no invite,
/// and a bundle from anyone but the inviter, import nothing.
@Suite(.scratchDirectory)
struct InviteJoinBundleTests {
    /// The room.
    static let room = try! RoomId("!bundle:example.org")
    /// The inviter.
    static let bob = try! UserId("@bob:example.org")
    /// Another member, who is not the inviter.
    static let carol = try! UserId("@carol:example.org")
    /// The server's time of the join's response.
    static let joinedAt = ServerInstant(milliseconds: 1_760_000_000_000)

    /// Bob invites the account and sends it a bundle; the stream then delivers the account's join. The join is recorded
    /// with bob and the response's `Date`, bob's earlier bundle becomes importable, and carol's stays stored.
    @Test func syncedJoinFromAnInviteLetsTheInvitersBundleImport() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.dateAnswers(Self.joinedAt)
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.join(nextBatch: "s2", invited: true)))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        try await Self.storeBundles(from: [Self.bob, Self.carol], receivedAt: Self.joinedAt.advanced(by: .seconds(-3_600)), in: local.writer)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.isJoined(in: snapshot) }
        let outcome = try await Self.outcome(in: local.writer)

        // Assert
        #expect(outcome.bobJoin == .joined(at: Self.joinedAt))
        #expect(outcome.carolJoin == .notRecorded)
        #expect(outcome.bobBundle == .importing)
        #expect(outcome.carolBundle == .stored)
    }

    /// A join the stream delivers for a room the account was never invited to records no inviter, so a bundle in it
    /// stays stored.
    @Test func joinWithoutAnInviteImportsNothing() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.dateAnswers(Self.joinedAt)
        local.server.answer(since: nil, with: .body(Self.join(nextBatch: "s1", invited: false)))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        try await Self.storeBundles(from: [Self.bob], receivedAt: Self.joinedAt.advanced(by: .seconds(-3_600)), in: local.writer)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.isJoined(in: snapshot) }
        let outcome = try await Self.outcome(in: local.writer)

        // Assert
        #expect(outcome.bobJoin == .notRecorded)
        #expect(outcome.bobBundle == .stored)
    }

    /// The join intent's recording (Fabric accepted the invite, Law 16) reports the join with the answer's `Date`
    /// before the stream shows it, and a bundle bob sends after the join finds the recorded join.
    @Test func acceptedInviteRecordsTheInviterWhenTheServerAnswers() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite, Self.create])
        let own = OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        let kind = MembershipKind(device: own, sender: harness.server, kinds: harness.kinds, route: .member)
        let answer = MembershipAnswer(answeredAt: .known(Self.joinedAt))
        let join = MembershipCommand(room: Self.room, action: .join(via: []))

        // Act
        _ = try await harness.write { txn throws(StoreFailure) in try kind.record(.request, answer, join, in: &txn) }
        let recorded = try await harness.write { txn throws(StoreFailure) in try BundleJoinWindows.join(Self.room, inviter: Self.bob, in: txn) }

        // Assert
        #expect(recorded == .joined(at: Self.joinedAt))
    }

    /// Whether the account's membership of the room is `join`.
    private static func isJoined(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
            return false
        }
        return meta.ownMembership == .joined
    }

    /// Stores a bundle of the room from each of `senders`, received at `receivedAt`.
    private static func storeBundles(from senders: [UserId], receivedAt: ServerInstant, in writer: FencedWriter) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            for sender in senders {
                try PendingBundleStore.store(room: room, inviter: try txn.intern(sender), file: Array("{}".utf8), receivedAt: receivedAt, in: &txn)
            }
        }
    }

    /// The recorded joins and the bundles' states.
    private static func outcome(in writer: FencedWriter) async throws -> BundleOutcome {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            let room = try txn.intern(Self.room)
            return BundleOutcome(
                bobJoin: try BundleJoinWindows.join(Self.room, inviter: Self.bob, in: txn),
                carolJoin: try BundleJoinWindows.join(Self.room, inviter: Self.carol, in: txn),
                bobBundle: try PendingBundleStore.bundle(room: room, inviter: try txn.intern(Self.bob), in: txn)?.state,
                carolBundle: try PendingBundleStore.bundle(room: room, inviter: try txn.intern(Self.carol), in: txn)?.state)
        }
    }

    /// The account's own invite from bob.
    private static let ownInvite = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#
    /// The room's create event, as stripped state.
    private static let create = #"{"type":"m.room.create","state_key":"","sender":"@bob:example.org","content":{"room_version":"11"}}"#

    /// A first response that holds the room as an invite from bob.
    private static func invite(nextBatch: String) -> [UInt8] {
        Array(#"{"next_batch":"\#(nextBatch)","rooms":{"invite":{"\#(room.rawValue)":{"invite_state":{"events":[\#(ownInvite),\#(create)]}}}}}"#.utf8)
    }

    /// The room under `join` with the account's join in its timeline; when `invited`, the state at the timeline's start
    /// holds the own invite from bob.
    private static func join(nextBatch: String, invited: Bool) -> [UInt8] {
        let me = LocalEngine.me.rawValue
        var state = SyntheticSync.baseState(room: room.rawValue, creator: bob.rawValue, encrypted: true)
        state.append(SyntheticSync.state("$bob-join", type: "m.room.member", key: bob.rawValue, sender: bob.rawValue, content: #"{"membership":"join"}"#))
        state.append(SyntheticSync.state("$carol-join", type: "m.room.member", key: carol.rawValue, sender: carol.rawValue, content: #"{"membership":"join"}"#))
        if invited {
            state.append(SyntheticSync.state("$own-invite", type: "m.room.member", key: me, sender: bob.rawValue, content: #"{"membership":"invite"}"#))
        }
        let join = SyntheticSync.state("$own-join", type: "m.room.member", key: me, sender: me, content: #"{"membership":"join"}"#)
        let member = #""\#(room.rawValue)":{"state":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(join)],"limited":true,"prev_batch":"p_bundle"}}"#
        return Array(#"{"next_batch":"\#(nextBatch)","rooms":{"join":{\#(member)}}}"#.utf8)
    }
}

/// What the store recorded for bob and carol after the join.
private struct BundleOutcome: Sendable {
    /// Bob's recorded join.
    let bobJoin: RecordedJoin
    /// Carol's recorded join.
    let carolJoin: RecordedJoin
    /// Bob's bundle's state.
    let bobBundle: BundleState?
    /// Carol's bundle's state.
    let carolBundle: BundleState?
}
