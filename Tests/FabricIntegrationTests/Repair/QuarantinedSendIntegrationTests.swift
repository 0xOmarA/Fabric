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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func faultInOneRoomQuarantinesItAndBlocksPlaintextUntilRepair() async throws {
        try await EngineFixture.with(suite: "w52-c20-plaintext") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let other = try await fixture.createRoom(name: "unaffected")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(other)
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
                try await eventually("the DM is quarantined and the other room committed", timeout: .seconds(60)) {
                    guard case .quarantined = try await owner.quarantine(of: dm) else {
                        return false
                    }
                    return try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.placed(committed, in: other, snapshot) }
                }
                let quarantinedEncryption = try await owner.encryption(of: dm)
                try await owner.submit(send)
                try await owner.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
                let held = try await proxy.pending().holds.contains("repair")
                let quarantineAtSend = try await owner.quarantine(of: dm)
                let sendsBeforeRepair = try await Self.roomSends(proxy)
                let encryptionReads = try await proxy.log().filter { $0.method == "GET" && ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/state/m.room.encryption/") }
                try await proxy.removeRule(fault)
                _ = try await proxy.release(name: "repair")
                try await eventually("the repair cleared the quarantine", timeout: .seconds(60)) { try await owner.quarantine(of: dm) == .clear }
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
            let received = try await bob.waitForMessage(body: "before the repair", timeout: .seconds(60))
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
