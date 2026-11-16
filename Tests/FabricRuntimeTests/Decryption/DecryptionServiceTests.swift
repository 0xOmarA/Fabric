import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Testing

/// The decryption service's bookkeeping (EI 1.20 to 1.22): key requests, withheld notices, redaction and
/// eviction, the sender check, the waiting lookup and the upgrade of pending sender evidence.
@Suite(.scratchDirectory)
struct DecryptionServiceTests {
    /// EI 1.22: undecryptable events of one session open one key request (and one `e2ee.requestKey` intent);
    /// when the key arrives the request is fulfilled and the waiting events decrypt in that transaction.
    @Test func undecryptableEventsOpenOneKeyRequestThatTheKeyFulfils() async throws {
        // Arrange
        let unit = try await KeySharingTests.ownDevices()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$a:fabric.test", "$b:fabric.test"], from: bob, session: &session)
        let id = try MegolmSessionIdText.of(initial)

        // Act
        let first = try await unit.decrypt(refs)
        let opened = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: id, in: txn) }
        let delivery = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        let after = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: id, in: txn) }

        // Assert
        #expect(first.undecryptable == [.keyNotYetReceived: 2])
        #expect(try await unit.unit.intents(of: RequestKeyKind.id) == 1)
        guard case .found(let request) = opened, case .found(let fulfilled) = after else {
            Issue.record("no key request was opened")
            return
        }
        #expect(request.state == .pending)
        #expect(fulfilled.state == .fulfilled)
        #expect(fulfilled.requestID == request.requestID)
        #expect(delivery.lateKeys.decrypted == 2)
    }

    /// EI 1.22: a request already sent owes a cancellation when its key arrives: the row is `cancelling` and the paced
    /// cancellation pass (`KeyCancellationJob`) is marked; nothing goes out in the transaction the key arrives in.
    @Test func sentKeyRequestIsCancelledWhenTheKeyArrives() async throws {
        // Arrange
        let unit = try await KeySharingTests.ownDevices()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$a:fabric.test"], from: bob, session: &session)
        let id = try MegolmSessionIdText.of(initial)
        _ = try await unit.decrypt(refs)
        try await unit.write { txn throws(StoreFailure) in try KeyRequestStore.setState(.sent, of: id, in: &txn) }
        let before = try await unit.unit.intents(of: SendToDeviceKind.id)

        // Act
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))

        // Assert
        #expect(try await unit.unit.intents(of: SendToDeviceKind.id) == before)
        let request = try await unit.read { txn throws(StoreFailure) in try KeyRequestStore.request(for: id, in: txn) }
        let pass = try await unit.read { txn throws(StoreFailure) in try JobMarks.next(job: KeyCancellationJob.name, limit: 1, in: txn) }
        guard case .found(let owed) = request else {
            Issue.record("the request row is gone")
            return
        }
        #expect(owed.state == .cancelling)
        #expect(!pass.isEmpty)
    }

    /// EI 1.20: a withheld notice re-classifies the session's waiting events without decrypting; an event whose
    /// held copy starts too late keeps `ratchetedPastIndex`.
    @Test func withheldNoticeReclassifiesWaitingEventsWithoutDecrypting() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let missing = try Megolm.newOutbound()
        var missingSession = missing
        let waiting = try await unit.events(["$w:fabric.test"], from: bob, session: &missingSession)
        let late = try Megolm.newOutbound()
        var lateSession = late
        let ratcheted = try await unit.events(["$r:fabric.test", "$r2:fabric.test"], from: bob, session: &lateSession)
        _ = try await unit.deliver(late, at: 1, creator: creator, provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(waiting + ratcheted)
        let notices = try [missing, late].map { session in
            Self.withheld(session: try MegolmSessionIdText.of(session), room: unit.room, sender: creator, from: bob)
        }
        let decryptions = unit.decryption.meter.megolmDecryptions

        // Act
        let summary = try await Self.applyToDevice(notices, in: unit)

        // Assert
        #expect(summary.withheldNotices == 2)
        #expect(try await unit.reason(of: waiting[0]) == .withheld(.unverified))
        #expect(try await unit.reason(of: ratcheted[0]) == .ratchetedPastIndex(firstKnown: MessageIndex(1)))
        #expect(unit.decryption.meter.megolmDecryptions == decryptions)
    }

    #if DEBUG
    /// Backbone 7.1: the to-device step runs on every sync response, so a batch with nothing to count writes no kept
    /// line; one that withholds two sessions writes its counts. No process writes the all-zero line, so the tap must
    /// never hear it. The tap hears every test running beside this one, and the test above writes the same ", 2 withheld
    /// notices" line, so only the lines of this test's own task count: it runs in a crash world of its own, which every
    /// line it writes carries as its origin.
    @Test func toDeviceBatchWithNothingToCountWritesNoLine() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let notices = try [try Megolm.newOutbound(), try Megolm.newOutbound()].map { session in
            Self.withheld(session: try MegolmSessionIdText.of(session), room: unit.room, sender: creator, from: bob)
        }
        let zeros = "to-device batch: 0 decrypted, 0 duplicates, 0 undecryptable, 0 discarded, 0 plaintext, 0 room keys, 0 forwarded keys, 0 withheld notices"
        let own = CrashScope(world: try TestScratch.newFolder(named: "to-device-lines"))

        // Act
        let lines = try await LogTap.listen { tap in
            try await CrashPoints.withScope(own) {
                _ = try await Self.applyToDevice([], in: unit)
                _ = try await Self.applyToDevice(notices, in: unit)
            }
            return tap.records.filter { $0.origin == .crashWorld(own.world) && $0.category == .crypto && $0.text.hasPrefix("to-device batch:") }
                .map(\.text)
        }

        // Assert
        #expect(!lines.contains(zeros))
        #expect(lines.contains { $0.hasSuffix(", 2 withheld notices") })
    }
    #endif

    #if DEBUG
    /// Backbone 7.2: a withheld notice's code is chosen by the sending device. A code the spec names is logged as it is;
    /// a code of the sender's own making is recorded and re-classifies the waiting event as withheld, and no emission,
    /// private values included, holds its text: the line says `unknown`.
    @Test func withheldCodeOfTheSendersMakingIsNeverLogged() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let chosen = "chosen-by-bob-\(UInt64.random(in: 1_000_000...9_999_999))"
        let known = try Megolm.newOutbound()
        let made = try Megolm.newOutbound()
        var madeSession = made
        let waiting = try await unit.events(["$m:fabric.test"], from: bob, session: &madeSession)
        _ = try await unit.decrypt(waiting)
        let notices = [
            Self.withheld(session: try MegolmSessionIdText.of(known), room: unit.room, sender: creator, from: bob),
            Self.withheld(session: try MegolmSessionIdText.of(made), room: unit.room, sender: creator, from: bob, code: chosen),
        ]

        // Act
        let lines = try await LogTap.listen { tap in
            _ = try await Self.applyToDevice(notices, in: unit)
            return tap.records.filter { $0.category == .crypto && $0.text.hasPrefix("withheld notice ") }
        }
        let holding = lines.filter { $0.text.contains(chosen) || $0.publicText.contains(chosen) }

        // Assert
        #expect(try await unit.reason(of: waiting[0]) == .withheld(.unknown(chosen)))
        #expect(lines.contains { $0.publicText.hasPrefix("withheld notice m.unverified recorded;") })
        #expect(lines.contains { $0.publicText.hasPrefix("withheld notice unknown recorded; 1 waiting events") })
        #expect(holding.isEmpty, "\(holding.map(\.publicText))")
    }
    #endif

    /// EI 1.20: an unencrypted withheld notice from another user than the events' sender is recorded but
    /// re-classifies none of the waiting events, so nobody can relabel someone else's messages as withheld.
    @Test func withheldNoticeFromAnotherUserLeavesWaitingEventsAlone() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let mallory = try UserId("@mallory:fabric.test")
        let missing = try Megolm.newOutbound()
        var session = missing
        let waiting = try await unit.events(["$w:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(waiting)
        _ = try await unit.write { txn throws(StoreFailure) in try txn.intern(mallory) }
        let notice = Self.withheld(
            session: try MegolmSessionIdText.of(missing), room: unit.room, sender: try UnitCreator.of(bob), from: mallory)

        // Act
        let summary = try await Self.applyToDevice([notice], in: unit)

        // Assert
        #expect(summary.withheldNotices == 1)
        #expect(try await unit.reason(of: waiting[0]) == .keyNotYetReceived)
    }

    /// C90, C41: redacting an event deletes its plaintext and keeps its index use, so another event replaying
    /// that index is still `duplicateIndex`.
    @Test func redactionDeletesPlaintextAndKeepsTheReplayGuard() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$original:fabric.test"], from: bob, session: &session)
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(refs)
        let replay = try await Self.replay(refs[0], as: "$replay:fabric.test", in: unit)
        let decryption = unit.decryption
        let room = unit.room

        // Act
        try await unit.write { txn throws(StoreFailure) in try decryption.eventRedacted(refs[0].nid, room: room, event: refs[0].id, in: &txn) }
        let replayed = try await unit.decrypt([replay])

        // Assert
        guard case .noRecord = try await unit.read(refs[0]) else {
            Issue.record("the redacted event still has a record")
            return
        }
        #expect(replayed.undecryptable == [.duplicateIndex: 1])
        #expect(try await Self.indexUses(in: unit) == 1)
    }

    /// DC 16, EI 1.20: evicting an event deletes its plaintext and its index use, so the table shrinks with
    /// eviction and the event decrypts again when a later page brings it back.
    @Test func evictionReleasesIndexUseAndTheEventDecryptsWhenRepaginated() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$old:fabric.test", "$kept:fabric.test"], from: bob, session: &session)
        _ = try await unit.deliver(initial, creator: try UnitCreator.of(bob), provenance: .backup(try BackupVersion("1")))
        _ = try await unit.decrypt(refs)
        let before = try await Self.indexUses(in: unit)
        let decryption = unit.decryption

        // Act
        try await unit.write { txn throws(StoreFailure) in try decryption.eventsEvicted([refs[0].nid], in: &txn) }
        let afterEviction = try await Self.indexUses(in: unit)
        let evicted = try await unit.read(refs[0])
        let repaginated = try await unit.decrypt([refs[0]])

        // Assert
        #expect(before == 2)
        #expect(afterEviction == 1)
        guard case .noRecord = evicted else {
            Issue.record("the evicted event still has a record")
            return
        }
        #expect(repaginated.decrypted == 1)
        #expect(try await Self.indexUses(in: unit) == 2)
    }

    /// EI 1.20, spec lines 81 to 91: an event whose session belongs to another user is `invalid(.senderMismatch)`
    /// unless that user's creating device is cross-signed by them; then it decrypts with the bridge binding.
    @Test func otherUsersSessionDecryptsOnlyFromTheirCrossSignedDevice() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bridge = try UserId("@bridge:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bridge, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let identity = try UnitCrossSigning.create(for: bridge)
        let device = try identity.deviceKeys(try DeviceId("BRIDGE"), secrets: secrets, crossSigned: true)
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$before:fabric.test", "$after:fabric.test"], from: carol, session: &session)
        _ = try await unit.deliver(initial, creator: creator, provenance: .backup(try BackupVersion("1")))

        // Act
        let unsigned = try await unit.decrypt([refs[0]])
        try await unit.write { txn throws(StoreFailure) in try identity.install([device], in: &txn) }
        let signed = try await unit.decrypt([refs[1]])

        // Assert
        #expect(unsigned.undecryptable == [.invalid(.senderMismatch): 1])
        #expect(signed.decrypted == 1)
        guard case .decrypted(let decrypted) = try await unit.read(refs[1]) else {
            Issue.record("the event of the cross-signed device did not decrypt")
            return
        }
        #expect(decrypted.sender.binding == .otherUsersDevice(bridge))
        #expect(decrypted.sender.evidence == .device(try DeviceId("BRIDGE"), curve25519: creator.curve, ed25519: creator.ed25519))
    }

    /// EI 1.20: every delivery runs the waiting lookup, also one that changes nothing: an event DC could not hand
    /// back when the session first arrived decrypts when an identical copy arrives later.
    @Test func unchangedCopyStillDecryptsWaitingEvents() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$late:fabric.test"], from: bob, session: &session)
        _ = try await unit.decrypt(refs)
        let held = UnitStoredEvents()
        let blind = CryptoIngest(
            device: unit.unit.own, creator: unit.creator,
            sources: DecryptionSources(events: held, membership: UnitVisibleMembership(), relevance: UnitMutedRelevance(), backup: NoKeyBackup()))
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: initial), at: MessageIndex(0)))
        let room = unit.room
        let version = try BackupVersion("1")

        // Act
        let first = try await unit.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: creator.curve, user: try txn.intern(bob), claimedEd25519: creator.ed25519)
            return try blind.decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)],
                in: &txn)
        }
        let second = try await unit.deliver(initial, creator: creator, provenance: .backup(try BackupVersion("1")))

        // Assert
        #expect(first.stored == 1)
        #expect(first.lateKeys.attempted == 0)
        #expect(second.unchanged == 1)
        #expect(second.lateKeys.decrypted == 1)
        guard case .decrypted = try await unit.read(refs[0]) else {
            Issue.record("the waiting event did not decrypt")
            return
        }
    }

    /// EI 1.16 step 4: a session whose sender's device list had not arrived records `pendingDevice` evidence;
    /// applying a `/keys/query` answer that does not list the device keeps it pending, and the answer that lists
    /// it upgrades the session's provenance and every decrypted event's recorded sender to the device.
    @Test func pendingEvidenceIsUpgradedWhenTheDeviceListArrives() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let pending = SenderEvidence.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)
        let initial = try Megolm.newOutbound()
        var session = initial
        let refs = try await unit.events(["$m:fabric.test"], from: bob, session: &session)
        _ = try await unit.deliver(initial, creator: creator, provenance: .direct(pending))
        _ = try await unit.decrypt(refs)
        let listing = try UnitCrossSigning.create(for: bob).deviceKeys(phone, secrets: secrets, crossSigned: false)
        let empty = DeviceKeysQueryResult(failedServers: [], devices: [bob: [:]], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
        let listed = DeviceKeysQueryResult(
            failedServers: [], devices: [bob: [phone: .valid(listing, listing.received ?? RawJSON(bytes: listing.jsonValue().encoded()))]],
            masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([bob], in: &txn) }

        // Act
        let summaries = try await unit.write { txn throws(StoreFailure) in
            let first = try DeviceQueryApplication.apply(empty, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
            _ = try tracker.markDirty([bob], in: &txn)
            let second = try DeviceQueryApplication.apply(listed, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
            return [first, second]
        }

        // Assert
        #expect(summaries.map(\.upgradedEvidence) == [0, 1])
        guard case .decrypted(let decrypted) = try await unit.read(refs[0]) else {
            Issue.record("the event is not decrypted")
            return
        }
        let resolved = SenderEvidence.device(phone, curve25519: creator.curve, ed25519: creator.ed25519)
        #expect(decrypted.provenance == .direct(resolved))
        #expect(decrypted.sender.evidence == resolved)
    }

    /// Applies plaintext to-device `events` in one transaction.
    static func applyToDevice(_ events: [JSONValue], in unit: DecryptionUnit) async throws -> ToDeviceSummary {
        let batch = try events.map { Decoded<ToDeviceEvent>.decode(from: try JSONDocument.parse($0.encoded()).root) }
        let context = IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: batch.count)
        let ingest = unit.ingest
        return try await unit.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
    }

    /// A plaintext `m.room_key.withheld` with `code` (`m.unverified` unless given) for `session`.
    static func withheld(
        session: FabricCore.MegolmSessionId, room: RoomId, sender: UnitCreator, from user: UserId, code: String = "m.unverified"
    ) -> JSONValue {
        [
            "sender": user.jsonValue(), "type": "m.room_key.withheld",
            "content": [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": room.jsonValue(), "session_id": session.jsonValue(),
                "sender_key": .string(sender.curve.base64), "code": .string(code),
            ],
        ]
    }

    /// A stored copy of `event` under another ID: the same ciphertext, a replay.
    static func replay(_ event: EncryptedEventRef, as id: String, in unit: DecryptionUnit) async throws -> EncryptedEventRef {
        let eventId = try EventId(id)
        let room = unit.room
        let ref = try await unit.write { txn throws(StoreFailure) in
            EncryptedEventRef(
                nid: try txn.intern(eventId, receivedIn: try txn.intern(room)).nid, id: eventId, sender: event.sender,
                originServerTimestamp: event.originServerTimestamp, content: event.content)
        }
        unit.events.add([StoredEncryptedEvent(room: room, event: ref)])
        return ref
    }

    /// The rows of the replay guard.
    static func indexUses(in unit: DecryptionUnit) async throws -> Int64 {
        try await unit.read { txn throws(StoreFailure) in try txn.query(IndexUseCount.all, NoBindings()).first ?? 0 }
    }
}

/// Counts the replay guard's rows.
private enum IndexUseCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM megolm_index_use" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
