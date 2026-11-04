import FabricCore
import FabricJSON
import FabricSQLite
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The account store's one real `SIGKILL` (docs/TESTING.md rule 5; lint L25 `store:accountStore`; BB-A2's kill clause).
/// Every other crash test of the account store halts a crash world in process at its boundaries (`CrashMatrix`); this
/// one checks, with a real process and the kernel's locks, that a kill between two segments of a catch-up leaves what
/// such a halt leaves and hands the account over as the design says. The inbox, the registry and `agent.sqlite` have
/// their own (`RealKillParityTests`).
@Suite(.scratchDirectory)
struct RealKillPerStoreSystemTests {
    /// BB-A2's `SIGKILL` clause during a handover: six rooms each hold a large message, so the agent's first sync
    /// response is applied in at least three segments (`SegmentBudget`'s 128 KiB of event bytes per segment). The agent
    /// owns, ignores the app's yield request (`--ignore-yields`), and its first `/sync` is held at its listener until
    /// the app waits for the account; the app is then stopped, the response let go, and the agent dies by `SIGKILL` at
    /// `sync.afterSegment(1)`. The store it leaves is sound and holds the two committed segments' messages and no
    /// position, as a halt at that boundary does (the position is committed only with the final segment). Once resumed,
    /// the app acquires on the lock's release with exactly the next generation and no clock advance, applies the
    /// response from the start again, and holds each of the six messages exactly once.
    @Test func accountStoreKilledBetweenSegmentsHandsOverWithTheNextGeneration() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            var messages: [EventId] = []
            for index in 0..<6 {
                let room = try await rig.room(createdBy: bob, joining: [alice])
                messages.append(try await rig.post(CatchUpMessage.body(index), to: room, as: bob, transaction: "catch-up-\(index)"))
            }
            let agent = try await rig.launch(
                .agent, crashPoints: [CrashPointRule(name: "sync.afterSegment", index: .exactly(1), action: .terminate)],
                arguments: ["--ignore-yields", "true"])
            _ = try await agent.listener.addRule(
                ProxyMatch(path: SystemSync.any.path, since: .absent), .hold(name: "catch-up", until: .release))
            let account = try await rig.signIn(alice, through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let app = try await rig.launch(.app)
            try await rig.settle()
            try await rig.stop(app)

            // Act
            let batchesBefore = agent.endedSyncBatches
            let released = try await agent.listener.release(name: "catch-up")
            let killed = try await agent.diesBeforeItsNextSyncBatchEnds(after: batchesBefore)
            try #require(killed, "the agent applied the response without dying at sync.afterSegment(1)")
            let left = try KilledAccountStore.read(account.key, root: rig.root, into: try TestScratch.newFolder(named: "killed-store"))
            try await rig.resume(app)
            let next = try await app.waitForOwning(account.key, after: first)
            try await rig.settle()
            let placed = try await app.eventStates(messages, account: account.key)

            // Assert
            #expect(released == 1)
            #expect(left.integrity == ["ok"])
            #expect(left.token == nil)
            #expect(left.messages == 4)
            #expect(next == first + 1)
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first])
            #expect(placed.map(\.event) == messages.map(\.rawValue))
            #expect(placed.map(\.placements) == [1, 1, 1, 1, 1, 1])
        }
    }
}

extension ProcessRigHost {
    /// How many sync batches the host reported ended so far (its `activity` events, PN 4.4).
    fileprivate var endedSyncBatches: Int {
        events(named: "activity").filter(Self.isEndedSyncBatch).count
    }

    /// Whether the host dies at its armed crash point before it reports the end of a sync batch beyond the first
    /// `ended`: `true` when it was killed there (`waitForCrashPoint()`), `false` when such a batch ended first (the
    /// point was never reached), so a host that applies the whole response fails the test instead of waiting for good.
    fileprivate func diesBeforeItsNextSyncBatchEnds(after ended: Int) async throws -> Bool {
        var seen = 0
        do {
            _ = try await next(event: "activity") { data in
                guard Self.isEndedSyncBatch(data) else {
                    return false
                }
                seen += 1
                return seen > ended
            }
        } catch {
            return try await waitForCrashPoint()
        }
        return false
    }

    /// Whether `data` is an `activity` event's end of a sync batch.
    private static func isEndedSyncBatch(_ data: JSONView) -> Bool {
        (try? data.decode(String.self, at: "work")) == "syncBatch" && (try? data.decode(String.self, at: "state")) == "ended"
    }

    /// Whether `event` is the end of a sync batch.
    private static func isEndedSyncBatch(_ event: PeerEvent) -> Bool {
        isEndedSyncBatch(event.data)
    }
}

/// The large messages of the catch-up: 48,000 bytes of body each, so two rooms fill one segment's 128 KiB of event
/// bytes and six rooms take three segments.
private enum CatchUpMessage {
    /// The body of the message of room `index`.
    static func body(_ index: Int) -> String {
        "catch-up \(index) " + String(repeating: "x", count: 48_000)
    }
}

/// What a killed agent left in the account store, read from a copy of its files (the database, its log and its
/// shared-memory index) taken while no process of the root runs, opened as a successor opens it.
private struct KilledAccountStore: Sendable {
    /// `PRAGMA integrity_check`'s rows.
    let integrity: [String]
    /// The stored `next_batch`, `nil` while none was committed.
    let token: String?
    /// The stored `m.room.message` events.
    let messages: Int

    /// Copies `account`'s store files under `root` into `folder` and reads the copy.
    static func read(_ account: AccountKey, root: URL, into folder: URL) throws -> KilledAccountStore {
        let source = root.appending(path: "accounts/\(account.rawValue)", directoryHint: .isDirectory)
        for name in ["store.sqlite", "store.sqlite-wal", "store.sqlite-shm"] {
            let file = source.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.copyItem(at: file, to: folder.appending(path: name, directoryHint: .notDirectory))
            }
        }
        let connection = try SQLiteConnection(path: folder.appending(path: "store.sqlite").path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let integrity = try texts(connection, "PRAGMA integrity_check")
        let token = try texts(connection, "SELECT token FROM sync_position WHERE token IS NOT NULL").first
        let messages = try integers(connection, "SELECT count(*) FROM event WHERE type = 'm.room.message'").first ?? 0
        return KilledAccountStore(integrity: integrity, token: token, messages: Int(messages))
    }

    /// The text column of every row `sql` returns.
    private static func texts(_ connection: SQLiteConnection, _ sql: String) throws -> [String] {
        let statement = try connection.prepareUncached(sql)
        var values: [String] = []
        while try statement.step() == .row {
            if case .text(let value) = statement.column(at: 0) {
                values.append(value)
            }
        }
        return values
    }

    /// The integer column of every row `sql` returns.
    private static func integers(_ connection: SQLiteConnection, _ sql: String) throws -> [Int64] {
        let statement = try connection.prepareUncached(sql)
        var values: [Int64] = []
        while try statement.step() == .row {
            if case .integer(let value) = statement.column(at: 0) {
                values.append(value)
            }
        }
        return values
    }
}
