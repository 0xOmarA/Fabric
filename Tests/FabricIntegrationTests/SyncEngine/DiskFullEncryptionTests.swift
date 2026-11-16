import FabricCore
import FabricE2EE
import FabricProtocol
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import SQLite3
import Testing

/// A full disk never makes an encrypted room read as unencrypted (C15, C62; DC 9.4 sticky tri-state, backbone 5.2
/// `diskFull`): whatever prefix of a response the store holds when its disk fills, EI's send decision sees the room's
/// encryption as unknown or encrypted, the engine reports itself blocked by storage and waits, and once space is back it
/// applies the rest. The disk fills by a test-VFS fault at each write of the response's commits in turn
/// (docs/TESTING.md "Crash injection"), the engine runs on a manual clock against an in-process server.
@Suite(.scratchDirectory)
struct DiskFullEncryptionTests {
    /// The initial sync of an account that joined an encrypted room commits as several units: the room's non-member
    /// state first, three events per part, so the room and its create commit in the first part and its encryption alone
    /// in the second; then bob's member; then the final part with the account's own member and the timeline. A dry run
    /// lists every write of those commits; then, on a fresh store each time (the cases side by side), the disk fills at
    /// each write: the engine reports `blocked(.storage(.full))` and waits on its clock, the room then reads unknown or
    /// encrypted (never unencrypted), unknown also where the room is stored and its encryption is not, and after space
    /// is freed and the engine's backoff has passed it applies the whole response, the room reading encrypted with Megolm.
    @Test func fullDiskAtEveryOrdinalNeverShowsAnEncryptedRoomUnencrypted() async throws {
        // Arrange
        let plan = try await DiskFullMatrix.dryRun()

        // Act
        let cases = try await DiskFullMatrix.run(fullAt: plan.writes)

        // Assert
        let encrypted = RoomEncryptionFact.encrypted(
            RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault), downgrade: .none)
        #expect(plan.commits >= 4, "the response committed in \(plan.commits) units")
        #expect(plan.final == encrypted)
        #expect(cases.map(\.position) == plan.writes)
        #expect(cases.allSatisfy { $0.refused == .failed(code: SQLITE_FULL) }, "\(cases.filter { $0.refused != .failed(code: SQLITE_FULL) }.map(\.position))")
        #expect(cases.allSatisfy { $0.first == .sleeping && $0.blocked }, "\(cases.filter { $0.first != .sleeping || !$0.blocked }.map(\.position))")
        #expect(cases.allSatisfy { $0.whileFull == .unknown || $0.whileFull == encrypted }, "\(cases.map { "\($0.position): \($0.whileFull)" })")
        #expect(Set(cases.map(\.whileFull)) == [.unknown, encrypted])
        #expect(cases.contains { $0.roomWhileFull == .stored && $0.whileFull == .unknown }, "\(cases.map { "\($0.position): \($0.roomWhileFull)" })")
        #expect(cases.allSatisfy { $0.afterRelease == .parked && $0.final == encrypted }, "\(cases.filter { $0.afterRelease != .parked || $0.final != encrypted }.map(\.position))")
        #expect(cases.allSatisfy { $0.end == .success(.terminating) })
    }
}

/// The disk-full matrix over `DiskFullEngine`.
private enum DiskFullMatrix {
    /// The response applied once without faults: the positions of its writes among the world's calls during the run,
    /// how many commits it made (syncs of the log) and the room's encryption afterwards.
    static func dryRun() async throws -> DiskFullPlan {
        let engine = try await DiskFullEngine.make()
        let start = engine.world.ledger
        let run = engine.start()
        guard case .parked = await run.settled() else {
            _ = await run.stopped()
            await engine.release()
            throw DiskFullMatrixFailure.dryRunDidNotPark
        }
        let calls = engine.world.ledger.since(start).events.filter { $0.role != .directory }
        let final = try await engine.encryption()
        _ = await run.stopped()
        await engine.release()
        let writes = calls.indices.filter { index in
            switch calls[index].operation {
            case .write, .truncate: true
            case .sync, .delete, .rename: false
            }
        }
        let commits = calls.count { event in
            if case .sync = event.operation { event.role == .wal } else { false }
        }
        return DiskFullPlan(writes: writes, commits: commits, final: final)
    }

    /// The cases of `positions`, each in a world, a store and on clocks of its own, so they run side by side (at most
    /// `width` at once) and none can see another's I/O; returned in the order of `positions`.
    static func run(fullAt positions: [Int], width: Int = 8) async throws -> [DiskFullCase] {
        try await withThrowingTaskGroup(of: DiskFullCase.self) { group in
            var waiting = positions.makeIterator()
            for _ in 0..<width {
                if let position = waiting.next() {
                    group.addTask { try await run(fullAt: position) }
                }
            }
            var finished: [DiskFullCase] = []
            while let done = try await group.next() {
                finished.append(done)
                if let position = waiting.next() {
                    group.addTask { try await run(fullAt: position) }
                }
            }
            return finished.sorted { $0.position < $1.position }
        }
    }

    /// One case: a fresh engine whose disk fills for good at the write at `position` of its run, read while full, then
    /// freed and woken.
    static func run(fullAt position: Int) async throws -> DiskFullCase {
        let engine = try await DiskFullEngine.make()
        let start = engine.world.ledger
        guard let ordinal = SQLiteIOOrdinal((start.lastOrdinal?.value ?? 0) + 1 + position) else {
            throw DiskFullMatrixFailure.noOrdinal(position)
        }
        engine.world.arm([SQLiteFaultRule(at: ordinal, .fullUntilReleased)])
        let run = engine.start()
        let first = await run.settled()
        let whileFull = try await engine.encryption()
        let roomWhileFull = try await engine.room()
        let refused = engine.world.ledger.since(start).events.first { $0.ordinal == ordinal && $0.role != .directory }?.outcome
        let blocked = engine.observer.activities.contains(.blocked(.storage(.full)))
        engine.world.releaseFull()
        let afterRelease = await run.wakeUntilSettled()
        let final = try await engine.encryption()
        let end = await run.stopped()
        await engine.release()
        return DiskFullCase(
            position: position, refused: refused, first: first, blocked: blocked, whileFull: whileFull, roomWhileFull: roomWhileFull,
            afterRelease: afterRelease, final: final, end: end)
    }
}

/// What the dry run found.
private struct DiskFullPlan {
    /// The positions of the run's writes and truncates among its counted calls, from 0.
    let writes: [Int]
    /// The commits of the response.
    let commits: Int
    /// The room's encryption once the response was applied.
    let final: RoomEncryptionFact
}

/// One case of the matrix.
private struct DiskFullCase {
    /// The position of the write the disk filled at.
    let position: Int
    /// What became of that write; nil when the run never reached it.
    let refused: SQLiteIOOutcome?
    /// What the engine did first.
    let first: DiskFullStep
    /// Whether it reported `blocked(.storage(.full))`.
    let blocked: Bool
    /// The room's encryption while the disk was full.
    let whileFull: RoomEncryptionFact
    /// Whether the store held the room while the disk was full.
    let roomWhileFull: DiskFullRoom
    /// What the engine did once space was back and its backoff passed.
    let afterRelease: DiskFullStep
    /// The room's encryption at the end.
    let final: RoomEncryptionFact
    /// How the engine ended.
    let end: Result<SyncStopReason, SyncEngineFailure>
}

/// Why the matrix could not run.
private enum DiskFullMatrixFailure: Error {
    /// The dry run did not reach the request from the response's `next_batch`.
    case dryRunDidNotPark
    /// No ordinal names the call at this position.
    case noOrdinal(Int)
}
