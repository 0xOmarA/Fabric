import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricStore
import Testing

/// The wall-clock budgets of EI 1.33 for decryption: pre-decryption of 500 events across 50 rooms in DC's prepare
/// stage, and the re-decryption of the 200 waiting events one transaction decrypts inline when their key arrives.
///
/// Budgets are measured, not counted, so they run in the bench suite (`scripts/test.sh bench`), alone and without
/// parallel tests, never in `unit`. FabricBench takes them over once it links FabricE2EE (EI 4.5,
/// `megolmDecrypt500Events` and `redecrypt200OnLateKey`). Sessions and events are made with Fabric's own Megolm:
/// these tests measure time, and the interop suite checks the cryptography against vodozemac. Each budget is
/// checked on the median of several runs, so one scheduling hiccup does not fail it.
///
/// EI 1.33's budgets are release-build budgets, and an unoptimised build runs this path about twenty times slower,
/// so the suite runs only in an optimised build: `swift test -c release -Xswiftc -enable-testing --filter
/// DecryptionBudget`.
@Suite(.serialized, .enabled(if: BuildOptimisation.current == .optimised, "EI 1.33 budgets hold for release builds"))
struct DecryptionBudgetTests {
    /// Rooms of the pre-decryption budget.
    static let rooms = 50
    /// Events per room of the pre-decryption budget.
    static let eventsPerRoom = 10
    /// Measured runs per budget.
    static let runs = 7

    /// EI 1.33: 500 encrypted events across 50 rooms, each room pre-decrypted concurrently on a snapshot of the
    /// app's four readers, take at most 15 ms.
    @Test func fiveHundredEventsAcrossFiftyRoomsPreDecryptWithinFifteenMilliseconds() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        var batches: [RoomBatch] = []
        for index in 0..<Self.rooms {
            let room = try RoomId("!room\(index):fabric.test")
            let initial = try Megolm.newOutbound()
            var session = initial
            let ids = (0..<Self.eventsPerRoom).map { "$r\(index)e\($0):fabric.test" }
            let refs = try await unit.events(ids, from: bob, session: &session, in: room)
            _ = try await unit.deliver(initial, creator: creator, provenance: .backup(try BackupVersion("1")), in: room)
            batches.append(RoomBatch(room: room, refs: refs))
        }
        let readers = try ReaderPool(
            store: unit.unit.bound.fixture.store, connections: ReaderCount.forRole(.app), profile: .app,
            sealing: unit.unit.bound.fixture.keys)
        let decryption = unit.decryption
        _ = try await Self.preDecrypt(batches, with: decryption, readers: readers)

        // Act
        var durations: [Duration] = []
        var decrypted: [Int] = []
        for _ in 0..<Self.runs {
            let start = ContinuousClock.now
            let prepared = try await Self.preDecrypt(batches, with: decryption, readers: readers)
            durations.append(ContinuousClock.now - start)
            decrypted.append(prepared)
        }

        // Assert
        #expect(decrypted == Array(repeating: Self.rooms * Self.eventsPerRoom, count: Self.runs))
        #expect(Self.median(durations) < .milliseconds(15))
    }

    /// EI 1.33: the transaction that delivers a late key and decrypts the 200 events waiting for it (the inline
    /// budget) takes at most 20 ms.
    @Test func twoHundredWaitingEventsDecryptInTheKeysTransactionWithinTwentyMilliseconds() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let creator = try UnitCreator.of(bob)
        var sessions: [MegolmOutboundState] = []
        for run in 0..<Self.runs {
            let initial = try Megolm.newOutbound()
            var session = initial
            let ids = (0..<DecryptionService.inlineBudget).map { "$k\(run)e\($0):fabric.test" }
            _ = try await unit.decrypt(try await unit.events(ids, from: bob, session: &session))
            sessions.append(initial)
        }

        // Act
        var durations: [Duration] = []
        var decrypted: [Int] = []
        for session in sessions {
            let start = ContinuousClock.now
            let delivery = try await unit.deliver(session, creator: creator, provenance: .backup(try BackupVersion("1")))
            durations.append(ContinuousClock.now - start)
            decrypted.append(delivery.lateKeys.decrypted)
        }

        // Assert
        #expect(decrypted == Array(repeating: DecryptionService.inlineBudget, count: Self.runs))
        #expect(Self.median(durations) < .milliseconds(20))
    }

    /// Pre-decrypts every batch concurrently, one task per room as DC's prepare stage does; returns how many
    /// events decrypted.
    static func preDecrypt(_ batches: [RoomBatch], with decryption: DecryptionService, readers: ReaderPool) async throws -> Int {
        try await withThrowingTaskGroup(of: Int.self) { group in
            for batch in batches {
                group.addTask {
                    let prepared = try await decryption.preDecrypt(batch.refs, room: batch.room, readers: readers)
                    return batch.refs.filter { ref in
                        guard case .decrypted = prepared.result(for: ref.nid)?.outcome else {
                            return false
                        }
                        return true
                    }.count
                }
            }
            return try await group.reduce(0, +)
        }
    }

    /// The median of `durations`.
    static func median(_ durations: [Duration]) -> Duration {
        let sorted = durations.sorted()
        return sorted.isEmpty ? .zero : sorted[sorted.count / 2]
    }
}

/// One room's encrypted events for the pre-decryption budget.
struct RoomBatch: Sendable {
    /// The room.
    let room: RoomId
    /// Its events.
    let refs: [EncryptedEventRef]
}

/// Whether this test bundle was compiled with optimisation, which EI 1.33's release budgets assume.
enum BuildOptimisation: Sendable, Equatable {
    /// `-c release`.
    case optimised
    /// `-c debug`.
    case unoptimised

    /// The configuration this bundle was compiled in.
    static var current: BuildOptimisation {
        #if DEBUG
            .unoptimised
        #else
            .optimised
        #endif
    }
}
