import CryptoKit
import FabricCore
@testable import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `e2ee.redecrypt` takes the sessions of every timeline the window shows first (EI 1.20; DESIGN.md 3.27.5 over 4.4's
/// H1), as intake gives their events `focused` priority: the conversation card's room and the rooms of the other
/// timelines the window shows (the thread card's, the search preview's).
@Suite(.scratchDirectory)
struct RedecryptFocusTests {
    /// The account.
    static let account = try! AccountKey("00112233445566778899aabbccddeeff")
    /// The room the conversation card shows.
    static let card = try! RoomId("!card:fabric.test")
    /// The room the search preview shows.
    static let preview = try! RoomId("!preview:fabric.test")
    /// A room nothing shows.
    static let elsewhere = try! RoomId("!elsewhere:fabric.test")

    /// With two sessions a chunk, the marked sessions waiting in the card's room and in the search preview's room are
    /// decrypted in the chunk ahead of their marks' order, besides the two most urgent marks; the one background mark
    /// of a room nothing shows waits for a later chunk.
    @Test func redecryptionTakesEveryShownTimelinesSessionsFirst() async throws {
        // Arrange
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "store")), account: Self.account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, BindingStandInModule.self, E2EEModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: TestKey(), feed: ChangeFeed())
        let instant = ManualTimeSource().continuous.continuousInstant
        let seeding = CommitContext(attention: .none, now: instant, receivedAt: instant)
        _ = try await writer.write(.commandImport(TraceID.random()), context: seeding) { txn throws(StoreFailure) in
            let card = try txn.intern(Self.card)
            let preview = try txn.intern(Self.preview)
            let elsewhere = try txn.intern(Self.elsewhere)
            let marks: [(String, RoomNid, Int64)] = [
                ("card-session", card, 4), ("preview-session", preview, 4), ("urgent-session", elsewhere, 1),
                ("summary-session", elsewhere, 2), ("background-session", elsewhere, 4),
            ]
            for (index, (session, room, priority)) in marks.enumerated() {
                try txn.execute(WaitingRowWrite.insert, Parameters(Int64(index + 1), room, session), effect: .bookkeeping)
                try txn.execute(MarkRowWrite.insert, Parameters(session, priority, Int64(index + 1)), effect: .bookkeeping)
            }
        }
        let shown = CommitContext(
            attention: .app(
                AppAttention(
                    window: .keyAndVisible, session: .active, lastInput: .last(instant),
                    timeline: .showing(VisibleTimeline(account: Self.account, room: Self.card, thread: .main, liveEdge: .visible, rows: [])),
                    alsoShown: [VisibleTimeline(account: Self.account, room: Self.preview, thread: .main, liveEdge: .visible, rows: [])])),
            now: instant, receivedAt: instant)
        let device = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("FOCUSDEVICE"), account: Self.account)
        let creator = IntentCreator(kinds: IntentKindRegistry())
        let job = RedecryptJob(
            decryption: DecryptionService(device: device, creator: creator, sources: .detached), limits: RedecryptLimits(eventsPerChunk: 2, sessionsPerChunk: 2))

        // Act
        _ = try await writer.write(.commandImport(TraceID.random()), context: shown) { txn throws(StoreFailure) in
            try job.commit(0, in: &txn)
        }
        let left = try await writer.write(.commandImport(TraceID.random()), context: seeding) { txn throws(StoreFailure) in
            try txn.query(FocusMarksLeft.all, NoBindings())
        }.value
        await writer.release()

        // Assert
        #expect(left == ["background-session"])
    }
}

/// Seeds one waiting event of a session in a room (`undecryptable`): event, room, session.
private enum WaitingRowWrite: StoreStatement {
    /// The row.
    case insert

    /// The event, the room and the session.
    typealias Bindings = Parameters<Int64, RoomNid, String>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, priority, first_seq) VALUES (?1, ?2, ?3, 1, 1, 4, ?1)"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Seeds a session's re-decryption mark (`redecrypt_mark`): session, priority, order.
private enum MarkRowWrite: StoreStatement {
    /// The row.
    case insert

    /// The session, the priority and the order.
    typealias Bindings = Parameters<String, Int64, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO redecrypt_mark (session_id, priority, marked_seq) VALUES (?1, ?2, ?3)" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The sessions still marked, by ID.
private enum FocusMarksLeft: StoreQuery {
    /// Every mark.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The session ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT session_id FROM redecrypt_mark ORDER BY session_id" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One fixed sealing key.
private struct TestKey: SealingKeyProvider {
    /// The key: SHA-256 of a constant.
    func currentSealingKey() -> SealingKeyRead {
        guard let key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("redecrypt focus".utf8))))) else {
            return .unavailable(.locked)
        }
        return .available(key)
    }
}
