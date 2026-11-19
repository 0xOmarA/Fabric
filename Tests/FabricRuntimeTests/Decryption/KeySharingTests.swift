import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Key requests and their answers (EI 1.22): requests go only to own devices cross-signed by the current
/// self-signing key and only after the key had 10 s to arrive by itself; incoming requests of own devices are
/// answered with a forward, a withheld notice or nothing.
@Suite(.scratchDirectory)
struct KeySharingTests {
    /// The request waits in observation while pending, then asks exactly the own devices cross-signed by the
    /// current self-signing key (never this device, never an unsigned own device) and becomes `sent`.
    @Test func keyRequestAsksOnlyCrossSignedOwnDevicesAfterTheWait() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        let server = RecordingToDeviceServer()
        let kind = RequestKeyKind(device: unit.unit.own, sender: server, custody: OpenCustody())
        let planned = RequestKeyPayload(session: request.session, room: unit.room, requestID: request.requestID, stage: .planned)

        // Act
        let frozen = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, planned, in: &txn) }
        guard case .awaitObservation(.send, let payload) = frozen else {
            Issue.record("freezing did not await observation: \(frozen)")
            return
        }
        let waiting = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.send, payload, in: snapshot) }
        let verdict = await kind.verify(.send, payload, trace: TraceID.random())
        let response = try await kind.runRemote(.send, payload, trace: TraceID.random())
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.send, response, payload, in: &txn) }

        // Assert
        #expect(waiting == .notYet)
        guard case .absent = verdict else {
            Issue.record("the arrival wait did not end in a send")
            return
        }
        let put = try #require(server.puts.first)
        #expect(server.puts.count == 1)
        #expect(put.target.contains("/sendToDevice/m.room_key_request/"))
        let devices = try JSONDocument.parse(put.body).root.member("messages").member(JSONKey(unit.unit.own.user.rawValue)).members()
        #expect(devices.map(\.key.rawValue) == ["TRUSTED"])
        let content = try #require(devices.first).value
        #expect(try content.decode(String.self, at: "action") == "request")
        #expect(try content.member("body").decode(String.self, at: "session_id") == request.session.rawValue)
        #expect(try await Self.state(of: request.session, in: unit) == .sent)
    }

    /// A message of a conversation on screen (recorded with the focused priority) is asked for at once: freezing goes
    /// straight to the send, without the 10-second wait for the key to arrive by itself (the owner's report of
    /// 2026-11-17: history on screen waited for its keys one request at a time). A message of a conversation not shown
    /// still waits.
    @Test func aShownConversationsKeyIsAskedForAtOnce() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        let kind = RequestKeyKind(device: unit.unit.own, sender: RecordingToDeviceServer(), custody: OpenCustody())
        let planned = RequestKeyPayload(session: request.session, room: unit.room, requestID: request.requestID, stage: .planned)

        // Act
        let unshown = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, planned, in: &txn) }
        try await unit.write { txn throws(StoreFailure) in try txn.execute(FocusWaiting.update, request.session.rawValue, effect: .bookkeeping) }
        let shown = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, planned, in: &txn) }

        // Assert
        guard case .awaitObservation(.send, _) = unshown else {
            Issue.record("a conversation not shown did not wait for the key to arrive by itself: \(unshown)")
            return
        }
        guard case .next(.send, let payload) = shown, case .frozen = payload.stage else {
            Issue.record("a shown conversation's key waited before it was asked for: \(shown)")
            return
        }
    }

    /// The waiting message reads as being asked for while its request waits to go out and while the sent request awaits
    /// the answer; when the two-minute answer wait ends unanswered, the intent sends nothing more, the message reads as
    /// its own reason again, and that commit re-reads the message. The request stays sent, so a late answer is still
    /// accepted.
    @Test func theKeyReadsAsAskedForUntilTheAnswerWaitEndsUnanswered() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        let server = RecordingToDeviceServer()
        let kind = RequestKeyKind(device: unit.unit.own, sender: server, custody: OpenCustody())
        let planned = RequestKeyPayload(session: request.session, room: unit.room, requestID: request.requestID, stage: .planned)

        // Act
        let pending = try await unit.reason(of: request.event)
        let frozen = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, planned, in: &txn) }
        guard case .awaitObservation(.send, let payload) = frozen else {
            Issue.record("freezing did not await observation: \(frozen)")
            return
        }
        let response = try await kind.runRemote(.send, payload, trace: TraceID.random())
        let recorded = try await unit.write { txn throws(StoreFailure) in try kind.record(.send, response, payload, in: &txn) }
        let sent = try await unit.reason(of: request.event)
        let awaiting = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.answer, payload, in: snapshot) }
        let verdict = await kind.verify(.answer, payload, trace: TraceID.random())
        let unanswered = try await kind.runRemote(.answer, payload, trace: TraceID.random())
        let ended = try await CryptoStore.write(unit.unit.bound.writer) { txn throws(StoreFailure) in
            try kind.record(.answer, unanswered, payload, in: &txn)
        }
        let after = try await unit.reason(of: request.event)

        // Assert
        #expect(pending == .askingOtherDevices(.keyNotYetReceived))
        guard case .awaitObservation(.answer, _) = recorded else {
            Issue.record("the send did not await the answer: \(recorded)")
            return
        }
        #expect(sent == .askingOtherDevices(.keyNotYetReceived))
        #expect(awaiting == .notYet)
        guard case .absent = verdict, case .succeeded = ended.value else {
            Issue.record("the answer wait did not end the intent")
            return
        }
        #expect(server.puts.count == 1)
        #expect(ended.record.changes.scopes(of: .decryption).contains(.event(unit.room, request.event.id)))
        #expect(after == .keyNotYetReceived)
        #expect(try await Self.state(of: request.session, in: unit) == .sent)
        #expect(RequestKeyKind.answerWait == .seconds(120))
    }

    /// A request whose intent ended before it went out (cancelled here, as a rejection or exhausted retries end it)
    /// asks nothing, so the waiting message reads as its own reason again.
    @Test func aRequestWhoseIntentEndedReadsAsItsOwnReason() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        var kinds = unit.unit.kinds
        try kinds.register(RequestKeyKind(device: unit.unit.own, sender: RecordingToDeviceServer(), custody: OpenCustody()))
        let control = IntentControl(kinds: kinds)
        let session = request.session
        let before = try await unit.reason(of: request.event)

        // Act
        let ended = try await unit.write { txn throws(StoreFailure) in
            guard case .found(let stored) = try KeyRequestStore.request(for: session, in: txn), let intent = stored.intent else {
                return CancelOutcome.noRow
            }
            return try control.cancel(intent, in: &txn)
        }
        let after = try await unit.reason(of: request.event)

        // Assert
        #expect(before == .askingOtherDevices(.keyNotYetReceived))
        #expect(ended == .cancelled)
        #expect(after == .keyNotYetReceived)
    }

    /// A key that arrives during the wait ends the request: the observation sees it, so the intent succeeds
    /// without sending anything.
    @Test func keyArrivingDuringTheWaitEndsTheRequestUnsent() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        let kind = RequestKeyKind(device: unit.unit.own, sender: RecordingToDeviceServer(), custody: OpenCustody())
        let planned = RequestKeyPayload(session: request.session, room: unit.room, requestID: request.requestID, stage: .planned)
        let frozen = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, planned, in: &txn) }
        guard case .awaitObservation(.send, let payload) = frozen else {
            Issue.record("freezing did not await observation: \(frozen)")
            return
        }
        let before = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.send, payload, in: snapshot) }

        // Act
        _ = try await unit.deliver(request.outbound, creator: try UnitCreator.of(request.sender), provenance: .backup(try BackupVersion("1")))
        let after = try await unit.read { snapshot throws(StoreFailure) in try kind.isObserved(.send, payload, in: snapshot) }

        // Assert
        #expect(before == .notYet)
        #expect(after == .observed)
        #expect(try await Self.state(of: request.session, in: unit) == .fulfilled)
    }

    /// A pending request whose intent ended without sending (here cancelled, as a rejection or exhausted retries
    /// end it) no longer stands: the next undecryptable event of the session opens a new request and intent.
    @Test func pendingRequestWhoseIntentEndedIsReplacedByTheNextUndecryptableEvent() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let request = try await Self.openRequest(in: unit)
        var kinds = unit.unit.kinds
        try kinds.register(RequestKeyKind(device: unit.unit.own, sender: RecordingToDeviceServer(), custody: OpenCustody()))
        let control = IntentControl(kinds: kinds)
        let session = request.session
        let ended = try await unit.write { txn throws(StoreFailure) in
            guard case .found(let stored) = try KeyRequestStore.request(for: session, in: txn), let intent = stored.intent else {
                return CancelOutcome.noRow
            }
            return try control.cancel(intent, in: &txn)
        }
        var outbound = request.outbound
        let later = try await unit.events(["$again:fabric.test"], from: request.sender, session: &outbound)

        // Act
        let summary = try await unit.decrypt(later)

        // Assert
        #expect(ended == .cancelled)
        #expect(summary.undecryptable == [.keyNotYetReceived: 1])
        let reopened = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: session, in: txn) }
        guard case .found(let replacement) = reopened else {
            Issue.record("no request stands for the session")
            return
        }
        #expect(replacement.state == .pending)
        #expect(replacement.requestID != request.requestID)
        #expect(try await unit.unit.intents(of: RequestKeyKind.id) == 1)
    }

    /// A device with no other own cross-signed device (the account's first, or its only one) opens no key request for
    /// undecryptable events: nobody could answer it. Three events of one unknown session leave no request and no intent,
    /// where each used to open one that was cancelled unsent at once, an intent and a log line per event.
    @Test func aLoneDeviceOpensNoKeyRequestNobodyCouldAnswer() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var outbound = initial
        let refs = try await unit.events(["$one:fabric.test", "$two:fabric.test", "$three:fabric.test"], from: bob, session: &outbound)
        let session = try MegolmSessionIdText.of(initial)

        // Act
        let summary = try await unit.decrypt(refs)
        let request = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: session, in: txn) }

        // Assert
        #expect(summary.undecryptable == [.keyNotYetReceived: 3])
        if case .found = request {
            Issue.record("a request was opened for a session no own device could share")
        }
        #expect(try await unit.unit.intents(of: RequestKeyKind.id) == 0)
    }

    /// `e2ee.answerRequests`: a cross-signed own device gets the session forwarded over Olm (after a key claim,
    /// as no Olm session to it exists), an unsigned own device gets `m.unauthorised`, and a request for a
    /// session this device does not hold is refused without an answer.
    @Test func answeringForwardsToCrossSignedOwnDeviceAndWithholdsFromTheRest() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let initial = try Megolm.newOutbound()
        let bob = try UserId("@bob:fabric.test")
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let held = try MegolmSessionIdText.of(initial)
        let own = unit.unit.own.user
        let requests = [
            Self.incoming(from: own, device: "TRUSTED", id: "r1", session: held.rawValue, room: unit.room),
            Self.incoming(from: own, device: "UNTRUSTED", id: "r2", session: held.rawValue, room: unit.room),
            Self.incoming(from: own, device: "TRUSTED", id: "r3", session: "bm90aGVsZA", room: unit.room),
        ]
        _ = try await DecryptionServiceTests.applyToDevice(requests, in: unit)
        let job = AnswerRequestsJob(device: unit.unit.own, creator: unit.creator)
        let toDevice = try await unit.unit.intents(of: SendToDeviceKind.id)

        // Act
        let planned = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planned else {
            Issue.record("no request was answerable")
            return
        }
        let output = try await job.compute(plan)
        let outcome = try await unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        let next = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }

        // Assert
        #expect(outcome == .progressed(processed: 3))
        guard case .drained = next else {
            Issue.record("requests stayed open")
            return
        }
        let counts = try await unit.read { txn throws(StoreFailure) in
            [
                try IncomingRequestStore.count(in: .answered, in: txn), try IncomingRequestStore.count(in: .answering, in: txn),
                try IncomingRequestStore.count(in: .refused, in: txn),
            ]
        }
        #expect(counts == [0, 1, 2], "the forward is answering until it leaves")
        #expect(try await unit.unit.intents(of: SendToDeviceKind.id) == toDevice + 2)
        #expect(try await unit.unit.intents(of: ClaimKeysKind.id) == 1)
    }

    /// A request from an own device cross-signed by the published self-signing key, while this device never verified the
    /// master key that signed it (the server's keys, not the account's, C64), gets `m.unauthorised` and no forward.
    @Test func answeringWithholdsFromCrossSignedOwnDeviceUnderAMasterNeverVerifiedHere() async throws {
        // Arrange
        let unit = try await Self.ownDevices(masterVerified: false)
        let initial = try Megolm.newOutbound()
        let bob = try UserId("@bob:fabric.test")
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let held = try MegolmSessionIdText.of(initial)
        _ = try await DecryptionServiceTests.applyToDevice(
            [Self.incoming(from: unit.unit.own.user, device: "TRUSTED", id: "r1", session: held.rawValue, room: unit.room)], in: unit)
        let job = AnswerRequestsJob(device: unit.unit.own, creator: unit.creator)
        let claims = try await unit.unit.intents(of: ClaimKeysKind.id)

        // Act
        let planned = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planned else {
            Issue.record("no request was answerable")
            return
        }
        let output = try await job.compute(plan)
        let outcome = try await unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }

        // Assert
        #expect(outcome == .progressed(processed: 1))
        let counts = try await unit.read { txn throws(StoreFailure) in
            [try IncomingRequestStore.count(in: .answered, in: txn), try IncomingRequestStore.count(in: .refused, in: txn)]
        }
        #expect(counts == [0, 1])
        #expect(try await unit.unit.intents(of: ClaimKeysKind.id) == claims)
    }

    /// `e2ee.answerRequests` while the own device list is stale (the batch that carried the request also carried
    /// `device_lists.changed` for the own user, as after an identity reset on another device): the cross-signed device's
    /// request is not answered and stays open, with no forward and no claim, until the list is read again. Before, it
    /// was judged by the self-signing key the device may just have lost, and the session forwarded.
    @Test
    func aRoomKeyRequestWaitsWhileTheOwnDeviceListIsStale() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let initial = try Megolm.newOutbound()
        let bob = try UserId("@bob:fabric.test")
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let held = try MegolmSessionIdText.of(initial)
        let own = unit.unit.own.user
        _ = try await DecryptionServiceTests.applyToDevice(
            [Self.incoming(from: own, device: "TRUSTED", id: "r1", session: held.rawValue, room: unit.room)], in: unit)
        let job = AnswerRequestsJob(device: unit.unit.own, creator: unit.creator)
        let fresh = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        let toDevice = try await unit.unit.intents(of: SendToDeviceKind.id)

        // Act
        try await unit.write { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(own) else {
                return
            }
            _ = try TrackedUserStore.markDirty(own, nid: nid, in: &txn)
        }
        let stale = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        let outcome = try await unit.write { txn throws(StoreFailure) in try job.commit(20, in: &txn) }
        let open = try await unit.read { txn throws(StoreFailure) in try IncomingRequestStore.count(in: .open, in: txn) }

        // Assert
        guard case .chunk = fresh else {
            Issue.record("the request was not answerable while the own list was fresh")
            return
        }
        guard case .drained = stale else {
            Issue.record("the request was answerable while the own device list was stale")
            return
        }
        #expect(outcome == .drained)
        #expect(open == 1)
        #expect(try await unit.unit.intents(of: SendToDeviceKind.id) == toDevice)
        #expect(try await unit.unit.intents(of: ClaimKeysKind.id) == 0)
    }

    /// The own list's state is being read again (`device_lists.changed` named the own user, as when another device reset
    /// the identity or signed a device out) when a request of the trusted device arrives: nothing is answered until the
    /// list's answer is applied. The refreshed list lets the answer queue, then the request counts as answered when
    /// the reply leaves (the audit's S-2 and S-5).
    @Test func aRequestWaitsWhileTheOwnListIsReadAgain() async throws {
        // Arrange
        let unit = try await Self.ownDevices()
        let initial = try Megolm.newOutbound()
        let bob = try UserId("@bob:fabric.test")
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let held = try MegolmSessionIdText.of(initial)
        let own = unit.unit.own.user
        try await unit.write { txn throws(StoreFailure) in _ = try TrackedUserStore.markDirty(own, nid: try txn.intern(own), in: &txn) }
        _ = try await DecryptionServiceTests.applyToDevice(
            [Self.incoming(from: own, device: "TRUSTED", id: "r1", session: held.rawValue, room: unit.room)], in: unit)
        let job = AnswerRequestsJob(device: unit.unit.own, creator: unit.creator)
        let toDevice = try await unit.unit.intents(of: SendToDeviceKind.id)

        // Act
        let whileRead = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        try await Self.ownListAnswered(in: unit)
        let planned = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planned else {
            Issue.record("the request stayed unanswered after the own list was read")
            return
        }
        let output = try await job.compute(plan)
        let outcome = try await unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }

        let queued = try await AnswerDeliveryTests.states(unit)
        let batch = try await AnswerDeliveryTests.batch(in: unit)
        try await unit.write { txn throws(StoreFailure) in try IncomingRequestStore.delivered(batch: batch, in: &txn) }
        let delivered = try await AnswerDeliveryTests.states(unit)

        // Assert
        guard case .drained = whileRead else {
            Issue.record("a request was answerable while the own list was being read again")
            return
        }
        #expect(outcome == .progressed(processed: 1))
        #expect(queued.answering == 1)
        #expect(queued.answered == 0)
        #expect(delivered.answering == 0)
        #expect(delivered.answered == 1)
        #expect(try await unit.unit.intents(of: SendToDeviceKind.id) == toDevice + 1)
    }

    /// A unit store whose own user has a cross-signed device `TRUSTED` and an unsigned device `UNTRUSTED`, with the
    /// identity's master key verified by this device unless `masterVerified` is false, and the own list answered.
    static func ownDevices(masterVerified: Bool = true) async throws -> DecryptionUnit {
        let unit = try await DecryptionUnit.make()
        let identity = try UnitCrossSigning.create(for: unit.unit.own.user)
        let trusted = try identity.deviceKeys(try DeviceId("TRUSTED"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let untrusted = try identity.deviceKeys(try DeviceId("UNTRUSTED"), secrets: try OlmAccountSecrets.generate(), crossSigned: false)
        let mac = try identity.deviceKeys(unit.unit.own.device, secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        try await unit.write { txn throws(StoreFailure) in
            try identity.install([trusted, untrusted, mac], in: &txn)
            if masterVerified {
                try identity.markVerifiedHere(in: &txn)
            }
        }
        try await ownListAnswered(in: unit)
        return unit
    }

    /// Records the own user's list as answered now (`fresh`), as an applied `/keys/query` leaves it.
    static func ownListAnswered(in unit: DecryptionUnit) async throws {
        let own = unit.unit.own.user
        try await unit.write { txn throws(StoreFailure) in
            _ = try TrackedUserStore.track(own, nid: try txn.intern(own), in: &txn)
            for query in try TrackedUserStore.pendingQueries(limit: 10, in: txn) where query.user == own {
                _ = try TrackedUserStore.recordQueried(query, validation: .never, in: &txn)
            }
        }
    }

    /// Records an undecryptable event of a new session from `@bob`, which opens a key request.
    static func openRequest(in unit: DecryptionUnit) async throws -> OpenedRequest {
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$asked:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(refs)
        let id = try MegolmSessionIdText.of(initial)
        let lookup = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: id, in: txn) }
        guard case .found(let request) = lookup, let event = refs.first else {
            throw KeySharingTestError.noRequest
        }
        return OpenedRequest(session: id, requestID: request.requestID, outbound: initial, sender: bob, event: event)
    }

    /// The state of the request for `session`.
    static func state(of session: FabricCore.MegolmSessionId, in unit: DecryptionUnit) async throws -> RequestState? {
        let lookup = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: session, in: txn) }
        guard case .found(let request) = lookup else {
            return nil
        }
        return request.state
    }

    /// A plaintext `m.room_key_request` of `user`'s device `device`.
    static func incoming(from user: UserId, device: String, id: String, session: String, room: RoomId) -> JSONValue {
        [
            "sender": user.jsonValue(), "type": "m.room_key_request",
            "content": [
                "action": "request", "requesting_device_id": .string(device), "request_id": .string(id),
                "body": ["algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": .string(session)],
            ],
        ]
    }
}

/// An opened key request.
struct OpenedRequest: Sendable {
    /// The session asked for.
    let session: FabricCore.MegolmSessionId
    /// The request ID.
    let requestID: String
    /// The session's outbound state at index 0, to deliver its key later.
    let outbound: MegolmOutboundState
    /// The sender of the waiting event.
    let sender: UserId
    /// The waiting event.
    let event: EncryptedEventRef
}

/// Why a setup failed.
enum KeySharingTestError: Error {
    /// No key request was opened.
    case noRequest
}

/// Records a session's waiting messages as a shown conversation's (`RedecryptPriority.focused`).
private enum FocusWaiting: StoreStatement {
    /// The update.
    case update

    /// The session.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE undecryptable SET priority = 1 WHERE session_id = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
