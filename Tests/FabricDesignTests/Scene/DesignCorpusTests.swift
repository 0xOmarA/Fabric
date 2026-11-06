import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The design corpus (DESIGN.md 5.2) seeds what its rows list into Fabric's store through the production paths.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DesignCorpusTests {
    /// Every row the corpus builds reaches Fabric's store: rooms under their names, encryption as each row says, the DM
    /// listed as direct, every person under their own name, and the peers' messages decrypted by Fabric's device; the
    /// corpus's settle fails at rest when any expectation is still unmet, so a render can never pass on absent data.
    /// The rows still to be built (`DesignCorpus.builtRows` lists the others) are W14.17's remaining work.
    @Test
    func designCorpusSeedsEveryListedState() async throws {
        // Arrange
        let rows = DesignCorpus.builtRows

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(rows)
            return (manifest, try await CorpusPresence.unmet(manifest, in: session))
        }

        // Assert
        #expect(run.value.0.rows == rows, "\(run.value.0.rows)")
        #expect(run.value.1.isEmpty, "\(run.value.1)")
        #expect(run.value.0.expectations.values.map(\.count).reduce(0, +) >= 20)
    }
}
