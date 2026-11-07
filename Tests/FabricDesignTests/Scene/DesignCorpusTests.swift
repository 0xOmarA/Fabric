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
    /// How many store facts each built row records: a row that silently stops seeding part of its table (a dropped
    /// reaction, a room no longer made) changes its count.
    static let expectationCounts: [CorpusRow: Int] = [
        .cast: 12, .aliceDirect: 6, .bobDirect: 7, .designReview: 41, .polls: 5, .glassExperiments: 5, .community: 7, .spaces: 21, .invites: 3,
        .accountData: 4, .upgrade: 1, .announcements: 2, .knock: 1, .undecryptable: 1, .heldRooms: 4,
    ]

    /// Every row the corpus builds reaches Fabric's store: rooms under their names, encryption as each row says, the DMs
    /// listed as direct, every person under their own name with the photographed people's photos, the peers' messages,
    /// relations, polls, photos, files and sticker decrypted by Fabric's device, Noor's own sends, reactions, Hide Alerts
    /// and recent emoji and the refused send, the enabled sticker pack, spaces and invites with their photos, removals
    /// and bans, the upgrade's
    /// successor and the read-only room's power levels, and the directory's listings on the world; the corpus's settle
    /// fails at rest when any expectation is still unmet, so a render can never pass on absent data. Each of 5.2's 24
    /// rows is either built or names what it waits for (`DesignCorpus.owedRows`).
    @Test
    func designCorpusSeedsEveryListedState() async throws {
        // Arrange
        let rows = DesignCorpus.builtRows

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(rows)
            return (manifest, try await CorpusPresence.unmet(manifest, in: session, worlds: scene.worlds))
        }

        // Assert
        #expect(run.value.0.rows == rows.sorted(), "\(run.value.0.rows)")
        #expect(run.value.1.isEmpty, "\(run.value.1)")
        #expect(Set(rows).union(DesignCorpus.ownSceneRows).union(DesignCorpus.owedRows.keys) == Set(CorpusRow.allCases))
        #expect(rows.count == 15, "\(rows)")
        #expect(run.value.0.expectations.mapValues(\.count) == Self.expectationCounts, "\(run.value.0.expectations.mapValues(\.count))")
    }

    /// Row 24: a guest signed in through the window's "Continue as Guest" on `example.org` joins Sam's Open Lounge, which
    /// lets guests join, through the window's room actions; Fabric's store holds the room under its name, unencrypted,
    /// with its guest access, Sam under his name and his welcome, and the registry holds the account as a guest's.
    @Test
    func designCorpusSeedsTheGuestRowInItsOwnScene() async throws {
        // Arrange
        let name = DesignCorpus.guestName

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signInAsGuest(named: name)
            let manifest = try await DesignCorpus(scene: scene, session: session).seedGuest()
            return (manifest, try await CorpusPresence.unmet(manifest, in: session, worlds: scene.worlds), await scene.everyAccountIsAGuest())
        }

        // Assert
        #expect(run.value.0.rows == [.guest])
        #expect(run.value.0.expectations[.guest]?.count == 5)
        #expect(run.value.1.isEmpty, "\(run.value.1)")
        #expect(run.value.2)
    }
}
