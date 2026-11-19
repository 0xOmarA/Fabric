import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// Power loss across the outbox's two files (search engine options 4.4; the lead's rule of 2026-11-17: an ordinary
/// power cut is repaired from the outbox, never answered with a rebuild, because for an evicted message the search
/// record is the only copy of its text). The account store commits with `synchronous = FULL`, the search file with
/// `NORMAL` as the app will (`SearchFileModule.attachedSettings`); outbox rows go only up to what a checkpoint pass made
/// durable. A `PowerCutMatrix` cuts the power at every durable instant of messages stored, drained and checkpointed,
/// under every power-loss model, and the next process opens the image and recovers.
@Suite(.scratchDirectory)
struct SearchFilePowerLossTests {
    /// At every cut, after the restart: every message whose store write returned is in the search file, none twice,
    /// and the open never asks for a rebuild. Some cuts fall between the store's commit and the search file's (the
    /// recovery redoes them); some after the deletion of rows the checkpoint made durable. Fails if rows are deleted
    /// before their changes are durable in the search file (the deliberate mistake: delete up to the applied commit),
    /// which a cut that loses the search file's last commits turns into a missing record or a rebuild verdict.
    @Test func everyPowerCutIsRepairedFromTheOutbox() async throws {
        // Arrange
        let workload = OutboxWorkload()
        let tally = OutboxTally()

        // Act
        let report = try await PowerCutMatrix.run(scenario: workload, models: OutboxWorkload.models) { cutCase, reading in
            tally.record(reading)
            return OutboxWorkload.violations(of: cutCase, in: reading)
        }

        // Assert
        #expect(report.findings == [], "\(report.findings.prefix(5))")
        #expect(report.cuts >= 10)
        #expect(tally.redoneAfterACut > 0)
    }
}

/// One step of the workload.
private enum OutboxStep: Sendable, Hashable, CustomStringConvertible {
    /// The store and the search file open, and the recovery runs.
    case open
    /// A message with this word is stored (its outbox row in the same transaction).
    case store(String)
    /// The drain writes the search file.
    case drain
    /// A checkpoint pass of the search file's log.
    case checkpoint

    /// The stored message's word.
    var word: String? {
        if case .store(let word) = self { word } else { nil }
    }

    /// The step as a finding names it.
    var description: String {
        switch self {
        case .open: "open"
        case .store(let word): "store \(word)"
        case .drain: "drain"
        case .checkpoint: "checkpoint"
        }
    }
}

/// What the next process finds after opening an image and recovering.
private enum OutboxReading: Sendable, Hashable {
    /// The words of the records, the verdict and how many rows the recovery redid.
    case recovered(words: [String], verdict: SearchFileVerdict, redone: Int64)
    /// Opening or recovering failed (described).
    case refused(String)
}

/// Counts what the readings show.
private final class OutboxTally: Sendable {
    /// Readings whose recovery redid rows.
    private let redone = Mutex(0)

    /// Records a reading.
    func record(_ reading: OutboxReading) {
        if case .recovered(_, _, let count) = reading, count > 0 {
            redone.withLock { $0 += 1 }
        }
    }

    /// Readings whose recovery redid rows.
    var redoneAfterACut: Int { redone.withLock { $0 } }
}

/// Messages stored, drained and checkpointed over a store from the template and a search file the seed created.
private struct OutboxWorkload: PowerCutScenario {
    /// The room.
    static let room = TestIDs.room("power")

    /// Three messages, each drained. The second is stored before any checkpoint, so its commit is where deleting rows
    /// up to the applied commit (not the checkpointed one) would take the first's row while the search file's commit of
    /// it is still unsynced; the checkpoint after the second drain makes both durable, and the third store deletes their
    /// rows; the third's drain is never checkpointed.
    var steps: [OutboxStep] {
        [.open, .store("alpha"), .drain, .store("bravo"), .drain, .checkpoint, .store("charlie"), .drain]
    }

    /// Every unsynced write lost, a seeded subset lost, a torn sector.
    static func models(_ point: PowerCutPoint) -> [PowerLossModel] {
        let seed: UInt64 =
            switch point {
            case .beforeCall(let ordinal): UInt64(ordinal.value)
            case .afterLastCall: 0
            }
        return [.allUnsyncedWritesLost, .seededSubsetLost(seed: seed), .tornSector(seed: seed)]
    }

    /// The account store from the template and the search file, both closed.
    func seed(_ root: URL) async throws {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        _ = try await StoreTemplates.createAccountStore(location, modules: try SearchStore.modules(), creator: .app)
        let harness = try await SearchFileHarness.open(root: root, checkpoints: .manual, fileCheckpoints: .manual)
        await harness.close()
    }

    /// The steps on the production stage, drain and writer; nothing checkpoints but the `checkpoint` steps.
    func operate(_ root: URL, steps: PowerCutSteps<OutboxStep>) async throws {
        var harness: SearchFileHarness?
        try await steps.perform { step in
            switch step {
            case .open:
                harness = try await SearchFileHarness.open(root: root, checkpoints: .manual, fileCheckpoints: .manual)
            case .store(let word):
                try await harness?.store.store([Self.message(word)], in: Self.room)
            case .drain:
                try await harness?.live.drain()
            case .checkpoint:
                _ = await harness?.file.checkpointNow()
            }
        }
        await harness?.close()
    }

    /// Opens the image as the app would and recovers.
    func read(_ image: URL) async -> OutboxReading {
        do {
            let harness = try await SearchFileHarness.open(root: image, checkpoints: .manual, fileCheckpoints: .manual)
            let words = try await harness.records().map(\.text).sorted()
            let reading = OutboxReading.recovered(words: words, verdict: harness.recovery.verdict, redone: harness.recovered.redone)
            await harness.close()
            return reading
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// The message of `word`.
    static func message(_ word: String) -> TestEvent {
        TestEvent.text("power-\(word)", word, at: 1_700_000_000_000 + Int64(word.count))
    }

    /// No returned message missing, none twice, nothing unknown, no rebuild.
    static func violations(of cutCase: PowerCutCase<OutboxStep>, in reading: OutboxReading) -> [String] {
        guard case .recovered(let words, let verdict, _) = reading else {
            return ["\(cutCase): the next open failed: \(reading)"]
        }
        var found: [String] = []
        let returned = cutCase.returned.compactMap(\.word)
        let missing = returned.filter { !words.contains($0) }
        if !missing.isEmpty {
            found.append("\(cutCase): records missing for \(missing)")
        }
        if Set(words).count != words.count {
            found.append("\(cutCase): a record twice: \(words)")
        }
        let known = Set(["alpha", "bravo", "charlie"])
        if !Set(words).isSubset(of: known) {
            found.append("\(cutCase): unknown records \(words)")
        }
        if verdict != .consistent {
            found.append("\(cutCase): the open asked for a rebuild (\(verdict))")
        }
        return found
    }
}
