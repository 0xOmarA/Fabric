import FabricAppRole
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The design corpus of DESIGN.md 5.2: every listed state is in Fabric's store after sync, read through the production
/// read paths, so a render can never pass on absent data.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DesignCorpusTests {
    /// Every row of the corpus table seeds, and Fabric's store then holds what each row made: rooms, members, decrypted
    /// messages, reactions, threads, edits, removals, invites, spaces, tags, account data, the upgrade, the read-only
    /// room, the undecryptable message, the failed send, the second account, the verified people, and the render-time
    /// states the scene can produce.
    @Test(.reservedServerSlots(3), .timeLimit(.minutes(60)))
    func designCorpusSeedsEveryListedState() async throws {
        // Arrange
        let rows = CorpusRow.allCases

        // Act
        let run = try await DesignScene.run { scene in
            _ = try await scene.signIn()
            let manifest = try await scene.seedCorpus(rows)
            let unmet = try await scene.waitForCorpus(manifest, rows: rows)
            return CorpusOutcome(seeded: manifest.rows, unmet: unmet)
        }

        // Assert
        #expect(run.value.seeded == rows)
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))")
    }
}

/// What a corpus run seeded and what its store lacked at the end.
struct CorpusOutcome {
    /// The rows with expectations.
    let seeded: [CorpusRow]
    /// The expectations the store did not meet, by row.
    let unmet: [CorpusRow: [CorpusExpectation]]
}
