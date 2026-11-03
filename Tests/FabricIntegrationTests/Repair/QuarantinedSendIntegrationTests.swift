import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A send into a room that a processing fault quarantined before its `m.room.encryption` was applied (C20, DC 6.9,
/// 12.4): the sync engine, the batch applier, the repair and the send pipeline as the owner wires them, against
/// tuwunel through the fault proxy, with Bob on nio as the encrypted DM's other side and the oracle that decrypts.
@Suite(.scratchDirectory)
struct QuarantinedSendIntegrationTests {
    /// C20: Bob creates an encrypted DM with Alice. The proxy turns the DM's `timeline` into a string in every sync
    /// response that carries the DM as joined, so the batch carrying Alice's join and the room's state fails that
    /// room's processing: the applier quarantines the DM (none of its state is kept, its first membership is the
    /// joined section's) and commits the other room's message. The DM's encryption reads `unknown`, never
    /// unencrypted. A text submitted while the repair's `GET /state` is held reads the room's `m.room.encryption`
    /// from the state endpoint first and goes out once, as `m.room.encrypted`, which nio decrypts; no plaintext
    /// `PUT` ever reaches the proxy. Once the fault ends and the repair runs, the room is encrypted, healthy and its
    /// quarantine rows are gone. Before the quarantine recorded the first membership, the send failed as
    /// `notJoined`.
    ///
    /// Every wait is on the owner's change feed (`CommitWait`): a read of the store after each commit until it finds
    /// what the step waits for, never a poll against a deadline.
    @Test(.engineGate(.shared))
    func faultInOneRoomQuarantinesItAndBlocksPlaintextUntilRepair() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let other = try await fixture.createRoom(name: "unaffected")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await Self.settle(owner, prefix: "e2ee.uploadKeys")
            try await Self.awaitJoin(owner, other)
            try await bob.syncOnce()
            let dm = try await bob.createRoom(name: "DM", encryption: .encrypted, invite: [fixture.alice])
            let proxy = fixture.net.proxy
            let fault = try await proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/sync$"), .rewrite([.set(path: "rooms/join/\(dm.rawValue)/timeline", value: "fault")]))
            _ = try await proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/rooms/[^/]+/state$"), .hold(name: "repair", until: .release), times: 1)
            try await fixture.join(dm)
            let committed = try await fixture.send("still committed", to: other)
            let send = try SendRoomEventCommand.text("before the repair", in: dm)

            // Act
            let observed = try await owner.running { _ in
                try await Self.awaitCommit(owner, "the DM is quarantined and the other room committed") { snapshot throws(StoreFailure) -> Bool? in
                    guard case .quarantined = try snapshot.quarantine(of: .room(dm)), try EngineProbes.placed(committed, in: other, snapshot) else {
                        return nil
                    }
                    return true
                }
                let quarantinedEncryption = try await owner.encryption(of: dm)
                try await owner.submit(send)
                try await Self.awaitCommit(owner, "the send is recorded") { snapshot throws(StoreFailure) -> Bool? in
                    guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: snapshot) else {
                        return true
                    }
                    return isSent(record.phase) ? true : nil
                }
                let held = try await proxy.pending().holds.contains("repair")
                let quarantineAtSend = try await owner.quarantine(of: dm)
                let sendsBeforeRepair = try await Self.roomSends(proxy)
                let encryptionReads = try await proxy.log().filter { $0.method == "GET" && ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/state/m.room.encryption/") }
                try await proxy.removeRule(fault)
                _ = try await proxy.release(name: "repair")
                try await Self.awaitCommit(owner, "the repair cleared the quarantine") { snapshot throws(StoreFailure) -> Bool? in
                    try snapshot.quarantine(of: .room(dm)) == .clear ? true : nil
                }
                return QuarantinedSendObservation(
                    quarantinedEncryption: quarantinedEncryption, repairHeldAtSend: held, quarantinedAtSend: quarantineAtSend != .clear,
                    sendsBeforeRepair: sendsBeforeRepair, encryptionReads: encryptionReads.count)
            }
            let repairedEncryption = try await owner.encryption(of: dm)
            let items = try await owner.quarantineItems(of: dm)
            let health = try await owner.health(of: dm)
            let sends = try await Self.roomSends(proxy)
            let puts = setup.sender.puts
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "before the repair")
            await owner.release()
            await bob.stop()

            // Assert
            #expect(observed.quarantinedEncryption == .unknown)
            #expect(observed.repairHeldAtSend)
            #expect(observed.quarantinedAtSend)
            #expect(observed.encryptionReads >= 1)
            #expect(observed.sendsBeforeRepair.count == 1)
            #expect(observed.sendsBeforeRepair.allSatisfy { $0.contains("/send/m.room.encrypted/") })
            guard case .encrypted = repairedEncryption else {
                Issue.record("the repaired DM is not encrypted: \(repairedEncryption)")
                return
            }
            #expect(items.isEmpty)
            #expect(health == .healthy)
            #expect(sends == observed.sendsBeforeRepair)
            #expect(puts.map(\.transaction) == [send.transaction])
            #expect(puts.map(\.eventType.rawValue) == ["m.room.encrypted"])
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// The decoded paths of every room-event `PUT` the proxy saw.
    private static func roomSends(_ proxy: FaultProxy) async throws -> [String] {
        try await proxy.log().filter { $0.method == "PUT" }.map { $0.path.removingPercentEncoding ?? $0.path }.filter { $0.contains("/send/") }
    }

    /// Runs the intent engine alone until no live intent of `prefix` is left, read after each of its commits.
    private static func settle(_ owner: SendOwner, prefix: String) async throws {
        _ = try await owner.running(sync: .off) { _ in
            try await awaitCommit(owner, "every \(prefix) intent settles") { snapshot throws(StoreFailure) -> Bool? in
                try snapshot.query(LiveIntentsOfKind.live, prefix + "%").isEmpty ? true : nil
            }
        }
    }

    /// Runs both engines until the store shows Alice joined to `room`, read after each commit of the sync engine.
    private static func awaitJoin(_ owner: SendOwner, _ room: RoomId) async throws {
        _ = try await owner.running { _ in
            try await awaitCommit(owner, "Alice's join is observed") { snapshot throws(StoreFailure) -> Bool? in
                try EngineProbes.ownMembership(of: room, snapshot) == 1 ? true : nil
            }
        }
    }

    /// The first non-nil result of `read` on a snapshot taken now and after each commit to the owner's store
    /// (`CommitWait`): the engines' progress is what wakes the read, never a deadline. A read that fails, or a feed
    /// that ends before `read` finds anything, fails the test with `what`.
    @discardableResult
    private static func awaitCommit<Value: Sendable>(
        _ owner: SendOwner, _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = owner.readers
        let found = await CommitWait.until(feed: owner.feed) { () async -> Result<Value, StoreFailure>? in
            do throws(StoreFailure) {
                return try await readers.read(read).value.map { .success($0) }
            } catch {
                return .failure(error)
            }
        }
        guard let found else {
            throw QuarantinedSendWaitFailure.feedEnded(what)
        }
        return try found.get()
    }
}

/// Why a wait of the quarantined-send test ended without what it waited for.
enum QuarantinedSendWaitFailure: Error {
    /// The owner's change feed ended before the store showed `what`.
    case feedEnded(String)
}

/// What the DM showed while it was quarantined.
struct QuarantinedSendObservation: Sendable {
    /// Its encryption right after the quarantine.
    let quarantinedEncryption: FabricSync.RoomEncryption
    /// Whether the repair's state read was still held when the send was recorded.
    let repairHeldAtSend: Bool
    /// Whether the room was still quarantined when the send was recorded.
    let quarantinedAtSend: Bool
    /// The decoded paths of the room-event `PUT`s the proxy saw by then.
    let sendsBeforeRepair: [String]
    /// The reads of the room's `m.room.encryption` from the state endpoint by then.
    let encryptionReads: Int
}

/// The repair reads the quarantined-send test makes of the owner's store.
extension SendOwner {
    /// The room's `quarantine` row.
    func quarantine(of room: RoomId) async throws -> QuarantineState {
        try await read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(room)) }
    }

    /// The room's `quarantine_item` rows (the store reads them only on the writer).
    func quarantineItems(of room: RoomId) async throws -> [String] {
        try await write { txn throws(StoreFailure) in try txn.quarantineItems(of: .room(room)).map(\.key.rawValue) }
    }

    /// The room's health.
    func health(of room: RoomId) async throws -> RoomHealth {
        try await read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: room, in: snapshot) }
    }

    /// DC's encryption state of the room, as a send reads it.
    func encryption(of room: RoomId) async throws -> FabricSync.RoomEncryption {
        let me = fixture.alice
        return try await read { snapshot throws(StoreFailure) in try RoomFacts(account: me).encryption(of: room, in: snapshot) }
    }
}
