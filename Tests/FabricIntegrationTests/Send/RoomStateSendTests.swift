import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Sends whose prerequisites read the room's state (DC 9.3 to 9.5, 12.4; C17, C35, C85, C86): the encryption state
/// fetched when unknown, the member list complete before the key goes out, and the first message of a new direct
/// chat encrypted for the invitee. nio decrypts what Fabric sent; tuwunel's member list and history are the other
/// oracles.
@Suite(.scratchDirectory)
struct RoomStateSendTests {
    /// C86: Alice only knows the room from its invite's stripped state, which never decides encryption; she joins and
    /// sends before any sync delivers the room's state, so the send reads `m.room.encryption` from the state endpoint
    /// and goes out encrypted, never in clear.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func strippedEncryptionStillSendsEncryptedAfterStateGet() async throws {
        try await EngineFixture.with(suite: "w71-c86") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await bob.createRoom(name: "Stripped", encryption: .encrypted, invite: [fixture.alice])
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.running { _ in
                try await eventually("the invite is stored", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == 2 }
                }
            }
            let before = try await owner.read { snapshot throws(StoreFailure) in try RoomFacts(account: fixture.alice).encryption(of: room, in: snapshot) }
            let send = try SendRoomEventCommand.text("encrypted although stripped", in: room)
            try await fixture.net.proxy.resetCounters()

            // Act
            try await owner.running(sync: .off) { _ in
                try await owner.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
                try await owner.submit(send)
                try await owner.waitForPhase(send.transaction, "the send is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
            }
            await owner.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "encrypted although stripped")
            let stateReads = try await fixture.net.proxy.log().filter { $0.method == "GET" && $0.path.contains("/state/m.room.encryption") }
            let sent = try await fixture.history(of: room).filter { $0.sender == fixture.alice }.map(\.type)
            await bob.stop()

            // Assert
            #expect(before == .unknown)
            #expect(!stateReads.isEmpty)
            #expect(sent.filter { $0 == "m.room.message" }.isEmpty)
            #expect(sent.filter { $0 == "m.room.encrypted" }.count == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// C17, R1-P10: a large encrypted room whose timeline went limited while Alice was away, with a member joining
    /// during the gap; incremental deltas carried every membership change, so the next send needs no `GET /members`
    /// and the member who joined during the gap decrypts it.
    @Test(
        .engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)),
        .disabled(
            if: HarnessEnvironment.current.profileSweep.runs(.lazyEverywhere),
            "it asserts that no member fetch is needed, which a lazy server makes necessary"))
    func gapInLargeEncryptedRoomNeedsNoMembersRefetch() async throws {
        try await EngineFixture.with(suite: "w71-c17") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            var crowd: [TestAccount] = []
            for index in 0..<20 {
                crowd.append(try await fixture.net.instance.registerUser(prefix: "member\(index)"))
            }
            let room = try await fixture.createRoom(name: "Large", encrypted: true, invite: [bob.account.userID] + crowd.map(\.userID))
            try await bob.join(room)
            for member in crowd {
                try await fixture.joinAs(member, room)
            }
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let first = try SendRoomEventCommand.text("before the gap", in: room)
            try await owner.running { _ in
                try await owner.submit(first)
                try await owner.waitForPhase(first.transaction, "the first send is recorded") { isSent($0) || $0 == nil }
            }
            let latecomer = try await fixture.peer("carol")
            try await fixture.invite(latecomer.account.userID, to: room)
            try await latecomer.join(room)
            let talker = crowd[0]
            for index in 0..<45 {
                try await fixture.sendAs(talker, "gap \(index)", to: room)
            }
            let readsBefore = setup.sender.memberReads
            let second = try SendRoomEventCommand.text("after the gap", in: room)

            // Act
            try await owner.running { _ in
                try await eventually("the latecomer is in the member list", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in
                        try RoomFacts(account: fixture.alice).members(of: room, in: snapshot).members.contains { $0.user == latecomer.account.userID }
                    }
                }
                try await owner.submit(second)
                try await owner.waitForPhase(second.transaction, "the second send is recorded") { isSent($0) || $0 == nil }
            }
            let coverage = try await owner.read { snapshot throws(StoreFailure) in try RoomFacts(account: fixture.alice).members(of: room, in: snapshot).completeness }
            await owner.release()
            try await latecomer.syncOnce()
            let received = try await latecomer.waitForMessage(body: "after the gap")
            let readsAfter = setup.sender.memberReads
            await latecomer.stop()
            await bob.stop()

            // Assert
            #expect(readsAfter == readsBefore)
            #expect(coverage.isComplete)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }
}

/// The step of a queued send.
extension SendOwner {
}

/// Completeness as a test reads it.
extension Completeness {
    /// Whether the member list is complete.
    var isComplete: Bool {
        if case .complete = self {
            return true
        }
        return false
    }
}

/// Server-side actions of other users and Alice's account data.
extension EngineFixture {
    /// Joins `room` as `account` directly on the server.
    func joinAs(_ account: TestAccount, _ room: RoomId) async throws {
        _ = try await net.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: account)
            .requiring(status: 200..<300, path: "join")
    }

    /// Sends a plain text as `account` directly on the server.
    func sendAs(_ account: TestAccount, _ text: String, to room: RoomId) async throws {
        _ = try await net.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(text)]),
            as: account
        ).requiring(status: 200..<300, path: "send")
    }

    /// Leaves `room` as `account` directly on the server.
    func leave(_ room: RoomId, as account: TestAccount) async throws {
        _ = try await net.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: account
        ).requiring(status: 200..<300, path: "leave")
    }

    /// Logs `account`'s user in again: a new device of the same user.
    func newDevice(of account: TestAccount) async throws -> TestAccount {
        let login = try await net.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                    "password": .string(account.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: account.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: account.password)
    }

    /// Alice's global account data of `type` as the server holds it.
    func accountData(_ type: String) async throws -> [String: [JSONValue]] {
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(alice.rawValue)/account_data/\(type)"), as: net.alice
        ).requiring(status: 200..<300, path: "account_data")
        var entries: [String: [JSONValue]] = [:]
        for member in try response.document().root.members() {
            entries[member.key.rawValue] = try member.value.elements().map { try $0.value() }
        }
        return entries
    }
}
