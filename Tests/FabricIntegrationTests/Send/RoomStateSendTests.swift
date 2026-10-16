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

    /// C85: Alice kicks Bob, invites him again and he rejoins, all through Fabric's membership intents and nio; the
    /// member list Fabric holds equals the server's joined members, and Bob decrypts Alice's next message.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func kickReinviteRejoinMatchesJoinedMembersAndBobDecrypts() async throws {
        try await EngineFixture.with(suite: "w71-c85") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.createRoom(name: "Kick", encrypted: true, invite: [bob.account.userID])
            try await bob.join(room)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let lane = Lane.serial(.room(room))
            let send = try SendRoomEventCommand.text("after the rejoin", in: room)

            // Act
            let members = try await owner.running { run in
                let kick = try await owner.submit(MembershipCommand(room: room, action: .kick(bob.account.userID)), lane: lane)
                _ = try await owner.settled(kick, "the kick is observed")
                let invite = try await owner.submit(MembershipCommand(room: room, action: .invite(bob.account.userID)), lane: lane)
                _ = try await owner.settled(invite, "the invite is observed")
                try await bob.syncOnce()
                try await bob.join(room)
                try await eventually("Bob's rejoin is synced", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.joinedMembers(of: room, snapshot) == 2 }
                }
                try await owner.submit(send)
                try await owner.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
                return try await owner.read { snapshot throws(StoreFailure) in try RoomFacts(account: fixture.alice).members(of: room, in: snapshot) }
            }
            await owner.release()
            let server = try await fixture.joinedMembers(of: room)
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "after the rejoin")
            await bob.stop()

            // Assert
            #expect(Set(members.members.filter { $0.membership == .join }.map(\.user.rawValue)) == server)
            #expect(members.completeness.isComplete)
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

    /// C17, leave-and-rejoin variant: Carol leaves and rejoins from a new device while Alice is away, and enough
    /// messages follow for the next batch to be limited. The incremental deltas carry both membership changes, so the
    /// member list equals tuwunel's joined members without `GET /members`; Alice's next send shares its session with
    /// Carol's current device, which decrypts it; and Carol's first message after the rejoin decrypts for Alice.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func carolLeftAndRejoinedDuringGapDecrypts() async throws {
        try await EngineFixture.with(suite: "w71-c17-rejoin") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let carol = try await fixture.peer("carol")
            let talker = try await fixture.net.instance.registerUser(prefix: "talker")
            let room = try await fixture.createRoom(name: "Rejoin", encrypted: true, invite: [bob.account.userID, carol.account.userID, talker.userID])
            try await bob.join(room)
            try await carol.join(room)
            try await fixture.joinAs(talker, room)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let first = try SendRoomEventCommand.text("before the gap", in: room)
            try await owner.running { _ in
                try await owner.submit(first)
                try await owner.waitForPhase(first.transaction, "the first send is recorded") { isSent($0) || $0 == nil }
            }
            await carol.stop()
            try await fixture.leave(room, as: carol.account)
            try await bob.invite(carol.account.userID, to: room)
            let rejoined = try await NioPeer.start(account: try await fixture.newDevice(of: carol.account), homeserver: fixture.net.instance.baseURL)
            try await rejoined.syncOnce()
            try await rejoined.join(room)
            try await rejoined.syncOnce()
            for index in 0..<45 {
                try await fixture.sendAs(talker, "gap \(index)", to: room)
            }
            let carolsWords = try await rejoined.sendText("carol is back", to: room)
            let readsBefore = setup.sender.memberReads
            let second = try SendRoomEventCommand.text("after the rejoin", in: room)

            // Act
            let read = try await owner.running { _ in
                try await eventually("Carol's first words after the rejoin are decrypted", timeout: .seconds(90)) {
                    try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(carolsWords, snapshot) } == "carol is back"
                }
                try await owner.submit(second)
                try await owner.waitForPhase(second.transaction, "the second send is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
                return try await owner.read { snapshot throws(StoreFailure) in try RoomFacts(account: fixture.alice).members(of: room, in: snapshot) }
            }
            let readsAfter = setup.sender.memberReads
            let sessions = try setup.sender.puts.map { try JSONDocument.parse($0.body).root.decode(String.self, at: "session_id") }
            let session = try #require(sessions.last)
            let shares = try await owner.read { snapshot throws(StoreFailure) in try SendShareProbes.sent(of: session, snapshot) }
            await owner.release()
            let server = try await fixture.joinedMembers(of: room)
            try await rejoined.syncOnce()
            let received = try await rejoined.waitForMessage(body: "after the rejoin")
            await rejoined.stop()
            await bob.stop()

            // Assert
            #expect(Set(read.members.filter { $0.membership == .join }.map(\.user.rawValue)) == server)
            #expect(read.completeness.isComplete)
            #expect(readsAfter == readsBefore)
            #expect(sessions.count == 2)
            #expect(shares.contains("\(carol.account.userID.rawValue)|\(rejoined.account.deviceID.rawValue)"))
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// C50: Alice's `/sync` answers are held back while she creates an encrypted direct chat with Bob and while she
    /// joins an encrypted room Bob created, and each time a message is submitted at once. The message into the new
    /// chat waits, without any request, until sync shows the join (the creation applies nothing locally); the message
    /// after the join reads the encryption state and the member list it lacks. Every message goes out as
    /// `m.room.encrypted`, never in clear, its Megolm session is shared with Bob's device, and nio decrypts both.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func delayedSyncAfterCreateAndJoinStillEncryptsForAll() async throws {
        try await EngineFixture.with(suite: "w71-c50") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            try await bob.syncOnce()
            let joined = try await bob.createRoom(name: "Joined", encryption: .encrypted, invite: [fixture.alice])
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.running { _ in
                try await eventually("the invite is stored", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: joined, snapshot) == OwnMembership.invited.rawValue }
                }
            }
            _ = try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", token: fixture.net.alice.accessToken), .delay(.seconds(3), at: .firstByte))
            let afterJoin = try SendRoomEventCommand.text("sent at once after the join", in: joined)
            let lane = Lane.serial(.room(joined))

            // Act
            let observed = try await owner.running { _ in
                let held = try await fixture.holdAliceSync()
                let creation = try await owner.submit(OpenDMCommand(user: bob.account.userID), lane: .independent)
                let created = try await eventuallyFinds("the chat's ID is recorded", timeout: .seconds(60)) { () async throws -> RoomId? in
                    guard case .known(let room) = try await owner.read({ snapshot throws(StoreFailure) in try RoomCreations.room(of: creation, in: snapshot) }) else {
                        return nil
                    }
                    return room
                }
                let afterCreate = try SendRoomEventCommand.text("sent at once after the creation", in: created)
                try await owner.submit(afterCreate)
                try await owner.submit(MembershipCommand(room: joined, action: .join(via: [])), lane: lane)
                try await owner.submit(afterJoin)
                try await owner.waitForPhase(afterJoin.transaction, "the message after the join is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
                let waiting = try await eventuallyFinds("the message after the creation waits for the join", timeout: .seconds(60)) { () async throws -> String? in
                    let step = try await owner.sendStep(afterCreate.transaction)
                    return step == SendRoomEventStep.awaitPrerequisites.rawValue ? step : nil
                }
                let ownWhileHeld = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: created, snapshot) }
                let putsWhileHeld = setup.sender.puts.map(\.transaction)
                try await fixture.releaseAliceSync(held)
                try await owner.waitForPhase(afterCreate.transaction, "the message after the creation is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
                return DelayedSyncObservation(
                    created: created, afterCreate: afterCreate.transaction, waiting: waiting, ownWhileHeld: ownWhileHeld, putsWhileHeld: putsWhileHeld)
            }
            let puts = setup.sender.puts
            let sessions = try puts.map { try JSONDocument.parse($0.body).root.decode(String.self, at: "session_id") }
            var shares: [Set<String>] = []
            for session in sessions {
                shares.append(try await owner.read { snapshot throws(StoreFailure) in try SendShareProbes.sent(of: session, snapshot) })
            }
            await owner.release()
            try await bob.syncOnce()
            try await bob.join(observed.created)
            try await bob.syncOnce()
            let createdMessages = try await bob.messages(in: observed.created)
            let joinedMessages = try await bob.messages(in: joined)
            await bob.stop()

            // Assert
            let bobsDevice = "\(bob.account.userID.rawValue)|\(bob.account.deviceID.rawValue)"
            #expect(observed.waiting == SendRoomEventStep.awaitPrerequisites.rawValue)
            #expect(observed.ownWhileHeld != OwnMembership.joined.rawValue)
            #expect(observed.putsWhileHeld == [afterJoin.transaction])
            #expect(puts.map(\.eventType.rawValue) == ["m.room.encrypted", "m.room.encrypted"])
            #expect(puts.map(\.transaction) == [afterJoin.transaction, observed.afterCreate])
            #expect(shares.map { $0.contains(bobsDevice) } == [true, true])
            #expect(joinedMessages.filter { $0.body == "sent at once after the join" }.map(\.decrypted) == [true])
            #expect(createdMessages.filter { $0.body == "sent at once after the creation" }.map(\.decrypted) == [true])
        }
    }

    /// C35: the first message into a new direct chat is submitted the moment the chat's creation succeeded, which is
    /// when sync placed the join (the creation's observation step): it goes out encrypted for the invitee, never for
    /// the sender alone, and nio, joining later, decrypts it. `m.direct` lists the chat afterwards (DC 9.5).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func encryptedDmFirstMessageWithin10msDecryptsForNio() async throws {
        try await EngineFixture.with(suite: "w71-c35") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            try await bob.syncOnce()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")

            // Act
            let opened = try await owner.running { run in
                let intent = try await owner.submit(OpenDMCommand(user: bob.account.userID), lane: .independent)
                _ = try await owner.settled(intent, "the chat is created")
                guard case .known(let room) = try await owner.read({ snapshot throws(StoreFailure) in try RoomCreations.room(of: intent, in: snapshot) }) else {
                    throw SendTestFailure.missing("the created room")
                }
                let send = try SendRoomEventCommand.text("first words", in: room)
                try await owner.submit(send)
                try await owner.waitForPhase(send.transaction, "the first message is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
                try await eventually("the m.direct edit settles", timeout: .seconds(60)) {
                    try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentsOfKind.live, "sync.sharedDocumentEdit%") }.isEmpty
                }
                return room
            }
            await owner.release()
            let invited = try await bob.syncOnce()
            try await bob.join(opened)
            try await bob.syncOnce()
            let messages = try await bob.messages(in: opened)
            let direct = try await fixture.accountData("m.direct")
            await bob.stop()

            // Assert
            #expect(invited.invited.contains(opened.rawValue))
            #expect(messages.filter { $0.body == "first words" }.map(\.decrypted) == [true])
            #expect(direct[bob.account.userID.rawValue] == [.string(opened.rawValue)])
        }
    }
}

/// What the delayed-sync test saw while Alice's sync was held.
private struct DelayedSyncObservation: Sendable {
    /// The new direct chat.
    let created: RoomId
    /// The message submitted into it at once.
    let afterCreate: TransactionId
    /// That message's step while sync was held.
    let waiting: String
    /// Alice's own membership code of the new chat then.
    let ownWhileHeld: Int64?
    /// The room-event `PUT`s Fabric had attempted then.
    let putsWhileHeld: [TransactionId]
}

/// The Megolm shares Alice's store holds.
enum SendShareProbes {
    /// `user|device` of every device the session `session` was sent to.
    static func sent(of session: String, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<String> {
        Set(try snapshot.query(SentShareProbe.ofSession, session))
    }
}

/// The devices a session's key was sent to.
private enum SentShareProbe: StoreQuery {
    /// By session ID.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// `user|device`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT u.user_id || '|' || k.device_id FROM key_share AS k JOIN user_ref AS u ON u.user_nid = k.user_nid WHERE k.session_id = ?1 AND k.state = 3"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The step of a queued send.
extension SendOwner {
    /// The step of the send whose row is `transaction`, or `nil` once its intent is gone.
    func sendStep(_ transaction: TransactionId) async throws -> String? {
        guard case .found(let record) = try await outgoing(transaction), case .found(let header) = try await intent(record.intent) else {
            return nil
        }
        return header.step
    }
}

/// Why a send test could not go on.
enum SendTestFailure: Error {
    /// Something the test expected to find was missing.
    case missing(String)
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

    /// Holds every `/sync` answer to Alice from now on, so nothing sync delivers reaches her store until
    /// `releaseAliceSync`. A long poll already on its way when the rule is added is not held, so account-data writes
    /// end the current long poll until the proxy holds an answer: from then on no unheld request is left (the engine
    /// has one `/sync` in flight at a time), and every later one is held too.
    func holdAliceSync() async throws -> ProxyRuleID {
        let rule = try await net.proxy.addRule(
            ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present, token: net.alice.accessToken), .hold(name: "alice-sync", until: .release))
        try await eventually("the proxy holds a sync answer", timeout: .seconds(60)) {
            _ = try await net.instance.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/user/\(alice.rawValue)/account_data/app.fabric.test.nudge",
                    body: ["nonce": .string(UUID().uuidString)]),
                as: net.alice
            ).requiring(status: 200..<300, path: "account_data")
            return try await net.proxy.pending().holds.contains("alice-sync")
        }
        return rule
    }

    /// Lets Alice's held `/sync` answers go and stops holding new ones.
    func releaseAliceSync(_ rule: ProxyRuleID) async throws {
        try await net.proxy.removeRule(rule)
        _ = try await net.proxy.release(name: "alice-sync")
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
