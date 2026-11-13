import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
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
    ///
    /// The retry delay lives only in the first engine's memory: once the failed attempt committed and the clocks
    /// settled, its retry timer sleeps the kind's first backoff, and the kill ends it with exactly one `PUT` sent. The
    /// next owner's engine finds the send due at once, so its resend goes out with the fixture's clocks unmoved.
    @Test
    func offlineEncryptedSendSurvives503AndKillWithIdenticalCiphertext() async throws {
        try await EngineFixture.with { fixture in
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
            let clocks = fixture.net.clocks
            setup.conditions.set(.unsatisfied)

            // Act
            let refused = try await first.running { _ in
                try await first.submit(send)
                setup.conditions.set(.satisfied)
                try await first.untilPuts(atLeast: 1, sending: send.transaction, "the refused PUT comes back")
                let answered = try await fixture.net.proxy.finishedLog { $0.method == "PUT" && $0.path.contains("/send/m.room.encrypted/") }
                let attempt = try await first.untilCommitted("the refused attempt is committed") { snapshot throws(StoreFailure) -> AttemptReading? in
                    guard case .found(let record) = try OutgoingRows.record(of: send.transaction, in: snapshot) else {
                        return .gone
                    }
                    guard case .found(let header) = try IntentRecords.header(of: record.intent, in: snapshot) else {
                        return .gone
                    }
                    return header.attempts >= 1 || header.state != .pending ? .intent(header.state, attempts: header.attempts) : nil
                }
                await clocks.settle()
                return RefusedAttempt(statuses: answered.map(\.status), attempt: attempt, retryDelay: first.retryDelay())
            }
            let putsBeforeKill = setup.sender.puts.count
            await first.release()
            let clockAtRestart = clocks.continuous.now
            let second = try await SendOwner.acquire(fixture, setup: setup)
            let resent = try await second.running { _ in
                let resent = try await second.untilPuts(atLeast: 2, sending: send.transaction, "the resent PUT comes back")
                try await second.waitForSent(send.transaction, "the send is recorded")
                return resent
            }
            let clockAtResend = clocks.continuous.now
            await second.release()
            try await bob.syncOnce()
            let received = try await bob.waitForMessage(body: "survives 503 and kill")
            let puts = setup.sender.puts
            let events = try await fixture.sent("m.room.encrypted", in: room)
            await bob.stop()

            // Assert
            #expect(refused.statuses == [503])
            #expect(refused.attempt == .intent(.pending, attempts: 1))
            #expect(refused.retryDelay == RetryPolicy.backoff(profile: SendRoomEventKind.profile, attempt: .first, jitter: .none))
            #expect(putsBeforeKill == 1)
            #expect(resent == .reached)
            #expect(clockAtResend == clockAtRestart)
            #expect(puts.count == 2)
            #expect(puts.map(\.transaction) == [send.transaction, send.transaction])
            #expect(Set(puts.map(\.body)).count == 1)
            #expect(Set(puts.map(\.eventType.rawValue)) == ["m.room.encrypted"])
            #expect(events.count == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// BB-A12: the process dies after the encrypting transaction committed (ratchet advanced, ciphertext and
    /// transaction ID frozen) and before the `PUT`; the next owner sends exactly that ciphertext under that
    /// transaction ID, nio decrypts it, and the session encrypted one message only (no second index used).
    ///
    /// Only the armed crash point ends the first owner's engine, and sync runs, so the wait for that end also reads the
    /// send for a stop (`SendRun.engineStopped(unlessStuck:_:)`): a send that fails, parks or backs off before the crash
    /// point fails the test at once.
    @Test
    func ciphertextCommittedBeforeRelease() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.settle(prefix: "e2ee.uploadKeys")
            try await first.awaitJoin(room)
            let send = try SendRoomEventCommand.text("frozen before release", in: room)
            let rule = CrashScopeRule(name: "send.afterFreezeBeforePut", match: .every, action: .fail)

            // Act
            try await CrashPoints.withRules([rule], world: fixture.store.paths.directory) { _ in
                try await first.running { run in
                    try await first.submit(send)
                    try await run.engineStopped(unlessStuck: send.transaction, "the send stops before the crash point")
                }
            }
            let frozen = try await first.payload(of: send.transaction)?.stage
            let putsBeforeRestart = setup.sender.puts.count
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForSent(send.transaction, "the send is recorded")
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
    /// and resumes when the keychain unlocks. Once the send's row shows it sending, the mirror's wait parking is raced
    /// against a `PUT` of its transaction coming back: the wait wins and no such `PUT` was recorded.
    @Test
    func transmitWaitsForCustodyMirror() async throws {
        try await EngineFixture.with { fixture in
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
                try await owner.waitForSent(warmUp.transaction, "the session is shared")
            }

            // Act
            let waiting = try await owner.running { _ in
                setup.custody.hold()
                try await owner.submit(send)
                try await owner.waitForArrival(send.transaction, "the send reaches transmit") { $0 == .sending || isSent($0) || $0 == nil }
                let race = await Self.race(setup, send.transaction)
                let racePuts = setup.sender.puts.filter { $0.transaction == send.transaction }.count
                setup.custody.lock()
                setup.custody.release()
                let heldPuts = setup.sender.puts.filter { $0.transaction == send.transaction }.count
                let frozen = try await owner.payload(of: send.transaction)?.stage
                setup.custody.unlock()
                try await owner.waitForSent(send.transaction, "the send is recorded")
                return MirrorWait(race: race, racePuts: racePuts, heldPuts: heldPuts, frozen: frozen)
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
            #expect(waiting.race == .mirrorWaitParked)
            #expect(waiting.racePuts == 0)
            #expect(waiting.heldPuts == 0)
            #expect(setup.custody.asked.contains(watermark))
            #expect(puts.count == 1)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// Attack R3-INTEGRITY-11: messages typed while the keychain is locked freeze nothing; an edit rewrites the
    /// queued message in place and a cancel deletes the other one without a redaction, so after the unlock the
    /// server holds one message with the edited text, no `m.replace` and no redaction.
    @Test
    func encryptedSendTypedWhileKeychainLockedStaysEditable() async throws {
        try await EngineFixture.with { fixture in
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
                let gated = try await owner.waitForArrival(kept.transaction, "the send waits for the keychain", Self.atOrPastCustodyGate)
                try #require(gated == .waiting(.custodyMirrorWritable))
                try await owner.submit(
                    EditOutgoingCommand(room: room, item: kept.transaction, content: edited, replacement: .generate()), lane: .serial(.room(room)))
                try await owner.submit(CancelOutgoingCommand(room: room, item: cancelled.transaction), lane: .serial(.room(room)))
                let stage = try await owner.payload(of: kept.transaction)?.stage
                let content = try await owner.repository.items(in: room).map(\.content)
                setup.custody.unlock()
                try await owner.waitForSent(kept.transaction, "the send is recorded")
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

    /// Whether a send's row shows the custody gate's wait or a phase only a send past that gate shows: the key shares'
    /// wait (`prepareShares` and `encrypt` come after the gate's custody check), `sending`, `sent`, or the row gone. A
    /// send that wrongly goes past the locked keychain therefore ends the wait at once, and the caller's `#require`
    /// fails, instead of holding the run until the watchdog while its shares wait for the same keychain.
    @Sendable
    private static func atOrPastCustodyGate(_ phase: OutgoingPhase?) -> Bool {
        switch phase {
        case .waiting(.custodyMirrorWritable), .waiting(.keyShares), .waiting(.serverAnswer), .waiting(.identityCheck), .sending, .sent, .none: true
        case .waiting(.ownJoinObserved), .waiting(.encryptionKnown), .waiting(.completeMembership), .waiting(.targetSent), .queued, .uploading,
            .blocked, .failed, .withdrawn:
            false
        }
    }

    /// One member of an object value.
    private static func member(_ key: JSONKey, of value: JSONValue) -> JSONValue? {
        guard case .object(let object) = value else {
            return nil
        }
        return object[key]
    }

    /// Which comes first once `transaction`'s send is sending: a wait parking at the custody mirror, or a `PUT` of the
    /// transaction coming back to the recorder; the other wait is cancelled.
    private static func race(_ setup: SendSetup, _ transaction: TransactionId) async -> MirrorRace {
        await withTaskGroup(of: MirrorRace.self, returning: MirrorRace.self) { group in
            group.addTask {
                await setup.custody.untilParked(1) == .reached ? .mirrorWaitParked : .cancelled
            }
            group.addTask {
                await setup.sender.untilPut(of: transaction) == .reached ? .putCameBack : .cancelled
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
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
    /// Which won the race of the mirror's wait against the send's `PUT`.
    let race: MirrorRace
    /// The `PUT`s of the send when the race ended.
    let racePuts: Int
    /// The `PUT`s of the send while the mirror held it.
    let heldPuts: Int
    /// Its stage then.
    let frozen: SendStage?
}

/// What ended `EncryptedSendTests.race`.
enum MirrorRace: Sendable, Equatable {
    /// A wait parked at the custody mirror.
    case mirrorWaitParked
    /// A `PUT` of the send came back.
    case putCameBack
    /// Neither: the racing task was cancelled.
    case cancelled
}

/// What the 503 test's first owner saw of its refused attempt.
struct RefusedAttempt: Sendable {
    /// The statuses the proxy answered the send's `PUT`s with.
    let statuses: [Int?]
    /// The send's intent once the refused attempt committed.
    let attempt: AttemptReading
    /// The first engine's retry timer, once the refused attempt committed and the clocks settled.
    let retryDelay: Duration?
}

/// The send's intent as the 503 test's first owner left it: a terminal outcome ends the wait as well as a recorded
/// attempt, since sync runs and the wait cannot fail at idle.
enum AttemptReading: Sendable, Equatable {
    /// The intent is in `state` after `attempts` attempts.
    case intent(IntentState, attempts: Int64)
    /// The outgoing row or its intent is gone.
    case gone
}

/// What a queue typed while the keychain was locked showed after the edit and the cancel.
struct LockedQueue: Sendable {
    /// The kept message's stage.
    let stage: SendStage?
    /// The contents of the room's outgoing items.
    let contents: [JSONObject]
}
