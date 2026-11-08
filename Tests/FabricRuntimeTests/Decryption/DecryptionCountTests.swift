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
        for session in 0..<2 {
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
        #expect(firstLaunch.decrypted == 40)
        #expect(prepared.count == 0)
        #expect(reapplied.alreadyDecrypted == 40)
        #expect(reapplied.decrypted == 0)
        #expect(shown == 40)
        #expect(relaunch.decryption.meter.megolmDecryptions == 0)
    }

    /// EI 1.20, backbone 2.3: one transaction delivers the keys of two sessions with 150 events each waiting for
    /// them, every fourth event a notify candidate. Exactly 200 of the 300 waiting events decrypt inline, all 75
    /// candidates among them; the first session's events fill the rest, and the second session, whose events did not
    /// all fit, is marked for the re-decryption job with its other 100 events still waiting.
    @Test func lateKeysDecryptAtMostTwoHundredWaitingEventsInlineCandidatesFirst() async throws {
        // Arrange
        let relevance = UnitMarkedRelevance()
        let unit = try await DecryptionUnit.make(relevance: relevance)
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        var sessions: [MegolmOutboundState] = []
        var refs: [EncryptedEventRef] = []
        for session in 0..<2 {
            let initial = try Megolm.newOutbound()
            var outbound = initial
            refs += try await unit.events((0..<150).map { "$late\(session)e\($0):fabric.test" }, from: bob, session: &outbound)
            sessions.append(initial)
        }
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
        var shown: Set<EventNid> = []
        var stillWaiting = 0
        for ref in refs {
            switch try await unit.read(ref) {
            case .decrypted: shown.insert(ref.nid)
            case .undecryptable(.keyNotYetReceived): stillWaiting += 1
            default: break
            }
        }

        // Assert
        #expect(waiting.undecryptable == [.keyNotYetReceived: 300])
        #expect(delivery.stored == 2)
        #expect(DecryptionBudget.standard.inlineEvents == 200)
        #expect(delivery.lateKeys.attempted == 200)
        #expect(delivery.lateKeys.decrypted == 200)
        #expect(delivery.lateKeys.deferredSessions == 1)
        #expect(shown.count == 200)
        #expect(candidates.allSatisfy { shown.contains($0.nid) })
        #expect(refs.prefix(150).allSatisfy { shown.contains($0.nid) })
        #expect(stillWaiting == 100)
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

