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

/// Encrypted sends against tuwunel with a nio peer (DC 12.2, 12.4, EI 1.7, 1.17): the ciphertext and transaction ID
/// commit before the request and are resent unchanged, the `PUT` waits for the custody mirror, and nothing is frozen
/// while the mirror is unavailable. nio (vodozemac) decrypts what Fabric sent; tuwunel's history and the recorded
/// request bodies are the other oracles.
@Suite(.scratchDirectory)
struct EncryptedSendTests {
    /// C34: a send typed offline goes out when the path returns, its first `PUT` answered 503; the process is then
    /// killed, and the next owner resends exactly the committed ciphertext under the same transaction ID; nio
    /// decrypts it and the server holds it once.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func offlineEncryptedSendSurvives503AndKillWithIdenticalCiphertext() async throws {
        try await EngineFixture.with(suite: "w71-c34") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.settle(prefix: "e2ee.uploadKeys")
            try await first.awaitJoin(room)
            let unavailable = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN", "error": "unavailable"]))
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .put, path: "/send/m\\.room\\.encrypted/"), .replace(unavailable, forward: .never), times: 1)
            let send = try SendRoomEventCommand.text("survives 503 and kill", in: room)
            setup.conditions.set(.unsatisfied)

            // Act
            try await first.running { _ in
                try await first.submit(send)
                setup.conditions.set(.satisfied)
                try await eventually("the first PUT was answered 503", timeout: .seconds(60)) { !setup.sender.puts.isEmpty }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
            }
            await second.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "survives 503 and kill")
            let puts = setup.sender.puts
            let events = try await fixture.sent("m.room.encrypted", in: room)
            await bob.stop()

            // Assert
            #expect(puts.count >= 2)
            #expect(Set(puts.map(\.transaction)) == [send.transaction])
            #expect(Set(puts.map(\.body)).count == 1)
            #expect(Set(puts.map(\.eventType.rawValue)) == ["m.room.encrypted"])
            #expect(events.count == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// BB-A12: the process dies after the encrypting transaction committed (ratchet advanced, ciphertext and
    /// transaction ID frozen) and before the `PUT`; the next owner sends exactly that ciphertext under that
    /// transaction ID, nio decrypts it, and the session encrypted one message only (no second index used).
    @Test(.engineGate(.exclusive), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func ciphertextCommittedBeforeRelease() async throws {
        try await EngineFixture.with(suite: "w71-a12", gate: .exclusive) { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.settle(prefix: "e2ee.uploadKeys")
            try await first.awaitJoin(room)
            let send = try SendRoomEventCommand.text("frozen before release", in: room)
            CrashPoints.arm(CrashPointRule(name: "send.afterFreezeBeforePut", index: .any, action: .fail))

            // Act
            try await first.running { run in
                try await first.submit(send)
                try await run.engineStopped()
            }
            CrashPoints.disarm(name: "send.afterFreezeBeforePut")
            let frozen = try await first.payload(of: send.transaction)?.stage
            let putsBeforeRestart = setup.sender.puts.count
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
            }
            let messages = try await second.read { snapshot throws(StoreFailure) -> Int64? in
                guard case .interned(let nid) = try snapshot.lookup(room), case .found(let session) = try OutboundMegolmStore.session(for: nid, in: snapshot)
                else {
                    return nil
                }
                return session.messages
            }
            await second.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "frozen before release")
            let puts = setup.sender.puts
            let events = try await fixture.sent("m.room.encrypted", in: room)
            await bob.stop()

            // Assert
            guard case .some(.frozen(let committed)) = frozen else {
                Issue.record("the send was not frozen when the process died: \(String(describing: frozen))")
                return
            }
            #expect(putsBeforeRestart == 0)
            #expect(puts.map(\.transaction) == [send.transaction])
            #expect(puts.map(\.body) == [committed.content.jsonValue().encoded()])
            #expect(events.map { Self.member("ciphertext", of: $0.content) } == [committed.content["ciphertext"]])
            #expect(events.map { Self.member("session_id", of: $0.content) } == [committed.content["session_id"]])
            #expect(messages == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// EI 1.7: an encrypted send's `PUT` waits until the custody mirror holds the watermark committed with its
    /// ciphertext; a mirror that becomes unavailable meanwhile keeps it in the readiness wait, which writes nothing
    /// and resumes when the keychain unlocks.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func transmitWaitsForCustodyMirror() async throws {
        try await EngineFixture.with(suite: "w71-mirror") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let warmUp = try SendRoomEventCommand.text("shares the session", in: room)
            let send = try SendRoomEventCommand.text("after the mirror", in: room)
            try await owner.running { _ in
                try await owner.submit(warmUp)
                try await owner.waitForPhase(warmUp.transaction, "the session is shared") { isSent($0) || $0 == nil }
            }

            // Act
            let waiting = try await owner.running { _ in
                setup.custody.hold()
                try await owner.submit(send)
                try await eventually("the PUT waits for the mirror", timeout: .seconds(60)) {
                    try await owner.phase(send.transaction) == .sending && setup.custody.parked > 0
                        && setup.sender.puts.allSatisfy { $0.transaction != send.transaction }
                }
                setup.custody.lock()
                setup.custody.release()
                let heldPuts = setup.sender.puts.filter { $0.transaction == send.transaction }.count
                let frozen = try await owner.payload(of: send.transaction)?.stage
                setup.custody.unlock()
                try await owner.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
                return MirrorWait(heldPuts: heldPuts, frozen: frozen)
            }
            await owner.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "after the mirror")
            let puts = setup.sender.puts.filter { $0.transaction == send.transaction }
            await bob.stop()

            // Assert
            guard case .some(.frozen(let committed)) = waiting.frozen, case .watermark(let watermark) = committed.custody else {
                Issue.record("the send waited without frozen ciphertext: \(String(describing: waiting.frozen))")
                return
            }
            #expect(waiting.heldPuts == 0)
            #expect(setup.custody.asked.contains(watermark))
            #expect(puts.count == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// Attack R3-INTEGRITY-11: messages typed while the keychain is locked freeze nothing; an edit rewrites the
    /// queued message in place and a cancel deletes the other one without a redaction, so after the unlock the
    /// server holds one message with the edited text, no `m.replace` and no redaction.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func encryptedSendTypedWhileKeychainLockedStaysEditable() async throws {
        try await EngineFixture.with(suite: "w71-locked") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let kept = try SendRoomEventCommand.text("typed while locked", in: room)
            let cancelled = try SendRoomEventCommand.text("cancelled while locked", in: room)
            let edited = JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "edited while locked")])
            setup.custody.lock()

            // Act
            let locked = try await owner.running { _ in
                try await owner.submit(kept)
                try await owner.submit(cancelled)
                try await owner.waitForPhase(kept.transaction, "the send waits for the keychain") { $0 == .waiting(.custodyMirrorWritable) }
                try await owner.submit(
                    EditOutgoingCommand(room: room, item: kept.transaction, content: edited, replacement: .generate()), lane: .serial(.room(room)))
                try await owner.submit(CancelOutgoingCommand(room: room, item: cancelled.transaction), lane: .serial(.room(room)))
                let stage = try await owner.payload(of: kept.transaction)?.stage
                let content = try await owner.repository.items(in: room).map(\.content)
                setup.custody.unlock()
                try await owner.waitForPhase(kept.transaction, "the send is recorded") { isSent($0) || $0 == nil }
                return LockedQueue(stage: stage, contents: content)
            }
            await owner.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "edited while locked")
            let history = try await fixture.history(of: room).filter { $0.sender == fixture.alice }
            await bob.stop()

            // Assert
            #expect(locked.stage != nil)
            #expect(locked.stage.map(Self.isFrozen) == false)
            #expect(locked.contents == [edited])
            #expect(history.filter { $0.type == "m.room.encrypted" }.count == 1)
            #expect(history.filter { $0.type == "m.room.redaction" }.isEmpty)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(try received.data.decode(String.self, at: "body") == "edited while locked")
        }
    }

    /// One member of an object value.
    private static func member(_ key: JSONKey, of value: JSONValue) -> JSONValue? {
        guard case .object(let object) = value else {
            return nil
        }
        return object[key]
    }

    /// Whether a stage holds frozen request bytes.
    private static func isFrozen(_ stage: SendStage) -> Bool {
        if case .frozen = stage {
            return true
        }
        return false
    }
}

/// What a send held at the custody wait showed.
struct MirrorWait: Sendable {
    /// The `PUT`s of the send while the mirror held it.
    let heldPuts: Int
    /// Its stage then.
    let frozen: SendStage?
}

/// What a queue typed while the keychain was locked showed after the edit and the cancel.
struct LockedQueue: Sendable {
    /// The kept message's stage.
    let stage: SendStage?
    /// The contents of the room's outgoing items.
    let contents: [JSONObject]
}
