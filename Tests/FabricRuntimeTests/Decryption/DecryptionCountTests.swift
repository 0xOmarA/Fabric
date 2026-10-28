import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// The count rows of EI 1.33 that FabricBench used to check only in its release report (owner decision 18,
/// TESTING rule 4): a relaunch performs zero Megolm decryptions before the first frame (C74), and one transaction's
/// late keys decrypt at most 200 waiting events inline, notify candidates first, marking the rest for the
/// re-decryption job (backbone 2.3, EI 1.20, attack R2-PERFORMANCE-11). FabricBench's `e2ee.coldStartZeroDecryptions`
/// and `e2ee.fourHundredForwardedKeysDecryptAtMostTwoHundredInline` still check the same counts on every run, and
/// report their time.
@Suite(.scratchDirectory)
struct DecryptionCountTests {
    /// C74, EI 1.33: once a launch has decrypted a room's events, a relaunch (a new decryption service over the
    /// same store, with a meter of its own) prepares nothing, finds every event already decrypted and shows every
    /// payload, with zero Megolm decryptions.
    @Test func relaunchOverDecryptedEventsMakesZeroMegolmDecryptions() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        var refs: [EncryptedEventRef] = []
        for session in 0..<5 {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            refs += try await unit.events((0..<20).map { "$s\(session)e\($0):fabric.test" }, from: bob, session: &outbound)
            _ = try await unit.deliver(initial, creator: creator, provenance: .backup(try BackupVersion("1")))
        }
        let firstLaunch = try await unit.decrypt(refs)
        let relaunch = unit.relaunchedIngest()
        let room = unit.room
        let all = refs

        // Act
        let prepared = try await unit.read { snapshot throws(StoreFailure) in
            try relaunch.decryption.preDecrypt(all, room: room, in: snapshot)
        }
        let reapplied = try await unit.write { txn throws(StoreFailure) in
            try relaunch.decryptRoomEvents(all, room: room, prepared: prepared, in: &txn)
        }
        var shown = 0
        for ref in refs {
            if case .decrypted = try await unit.read(ref) {
                shown += 1
            }
        }

        // Assert
        #expect(firstLaunch.decrypted == 100)
        #expect(prepared.count == 0)
        #expect(reapplied.alreadyDecrypted == 100)
        #expect(reapplied.decrypted == 0)
        #expect(shown == 100)
        #expect(relaunch.decryption.meter.megolmDecryptions == 0)
    }

    /// EI 1.20, backbone 2.3: one transaction delivers the keys of 300 sessions, each with one event waiting for it
    /// and every fourth event a notify candidate. Exactly 200 waiting events decrypt inline, all 75 candidates among
    /// them, and the 100 sessions whose events did not fit are marked for the re-decryption job.
    @Test func threeHundredLateKeysInOneTransactionDecryptTwoHundredInlineCandidatesFirst() async throws {
        // Arrange
        let relevance = UnitMarkedRelevance()
        let unit = try await DecryptionUnit.make(relevance: relevance)
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        let sessions = try (0..<300).map { _ in try Megolm.newOutbound() }
        let refs = try await unit.firstEvents(of: sessions, from: bob)
        let candidates = refs.enumerated().filter { $0.offset % 4 == 3 }.map(\.element)
        relevance.mark(candidates.map(\.nid))
        let waiting = try await unit.decrypt(refs)
        let copies = try sessions.map { session in
            try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        }
        let decryption = unit.decryption
        let room = unit.room
        let backup = try BackupVersion("1")

        // Act
        let delivery = try await unit.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: creator.curve, user: try txn.intern(creator.user), claimedEd25519: creator.ed25519)
            let roomNid = try txn.intern(room)
            return try decryption.deliver(
                copies.map { state in
                    InboundCopy(
                        state: state, room: roomNid, sender: sender, provenance: .backup(backup),
                        sharedHistory: .notShared)
                }, in: &txn)
        }
        var candidatesShown = 0
        for ref in candidates {
            if case .decrypted = try await unit.read(ref) {
                candidatesShown += 1
            }
        }

        // Assert
        #expect(waiting.undecryptable == [.keyNotYetReceived: 300])
        #expect(delivery.stored == 300)
        #expect(delivery.lateKeys.attempted == DecryptionService.inlineBudget)
        #expect(delivery.lateKeys.decrypted == 200)
        #expect(delivery.lateKeys.deferredSessions == 100)
        #expect(candidatesShown == 75)
    }
}

/// PN's notification relevance for the unit tests: the events a test marks are notify candidates, every other
/// event is muted.
final class UnitMarkedRelevance: NotificationRelevance {
    /// The candidates.
    private let candidates = Mutex<Set<EventNid>>([])

    /// No candidates.
    init() {}

    /// Makes `events` notify candidates.
    func mark(_ events: [EventNid]) {
        candidates.withLock { $0.formUnion(events) }
    }

    /// A candidate when marked, muted otherwise.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        .known(candidates.withLock { $0.contains(event.nid) } ? .candidate : .muted)
    }
}

extension DecryptionUnit {
    /// Stores the first event of each of `sessions`, sent by `sender`, in one write (one write per session would
    /// cost more than the test itself).
    fileprivate func firstEvents(of sessions: [MegolmOutboundState], from sender: UserId) async throws -> [EncryptedEventRef] {
        let room = self.room
        let built = try sessions.enumerated().map { index, session in
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string("late \(index)")], "room_id": room.jsonValue(),
            ]
            let encryption = try Megolm.encrypt(session, payload.encoded())
            return BuiltEvent(
                id: try EventId("$late\(index):fabric.test"),
                content: EncryptedEventContent(
                    payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try MegolmSessionIdText.of(session)))))
        }
        let refs = try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            return try built.map { event throws(StoreFailure) in
                EncryptedEventRef(
                    nid: try txn.intern(event.id, receivedIn: roomNid).nid, id: event.id, sender: sender,
                    originServerTimestamp: ServerInstant(milliseconds: 2_000), content: event.content)
            }
        }
        events.add(refs.map { StoredEncryptedEvent(room: room, event: $0) })
        return refs
    }
}

/// One event built for `firstEvents(of:from:)`.
private struct BuiltEvent: Sendable {
    /// Its ID.
    let id: EventId
    /// Its encrypted content.
    let content: EncryptedEventContent
}
