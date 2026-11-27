import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The design corpus (DESIGN.md 5.2) seeds what its rows list into Fabric's store through the production paths. Each
/// scene is a clone of the template its parts seeded once in the process (`DesignCorpusTemplate`), but row 21's sign-ins,
/// whose subject is the sign-in a clone skips; the large account's and the catch-up's templates are built before the
/// suite's tests.
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates([.largeAccount, .catchUp]))
struct DesignCorpusTests {
    /// The parts owed to packages outside W14.17, pinned so a part that silently stops being built (and is moved here)
    /// shows in this list's diff.
    static let owedParts: [RowPart: CorpusOwner] = [
        .userTagThroughFabric: .setTag, .uploadProgressDrawn: .uploadProgress, .federationRoomTrouble: .serverTrouble,
    ]

    /// The corpus's coverage, part by part and without a scene: every one of 5.2's 24 rows has parts; every part is
    /// made by the shared corpus, by a scene of its own, or owed with its owner (the owed ones exactly `owedParts`);
    /// and the rows with shared parts are exactly the built rows. The renders' settle fails at rest when an expectation
    /// of what they seed is unmet, so a render still never passes on absent data.
    @Test
    func designCorpusCoversEveryListedRow() {
        // Arrange
        let parts = RowPart.allCases

        // Act
        let rowsWithParts = Set(parts.map(\.row))
        let owed = parts.reduce(into: [RowPart: CorpusOwner]()) { owed, part in
            if case .owed(let owner) = part.coverage {
                owed[part] = owner
            }
        }
        let shared = Set(parts.filter { $0.coverage == .shared })
        let ownScene = parts.filter { if case .ownScene = $0.coverage { true } else { false } }

        // Assert
        #expect(Set(CorpusRow.allCases).subtracting(rowsWithParts).sorted() == [], "rows without parts")
        #expect(owed == Self.owedParts, "\(owed)")
        #expect(Set(owed.values).isSubset(of: Set(CorpusOwner.allCases)), "\(owed)")
        #expect(!owed.values.contains { $0.builtInto == "W14.17b" }, "parts W14.17b still owes: \(owed)")
        #expect(Set(shared.map(\.row)) == Set(DesignCorpus.builtRows), "rows with shared parts against the built rows")
        #expect(Set(DesignCorpus.ownSceneRows).isSubset(of: Set(ownScene.map(\.row))), "\(DesignCorpus.ownSceneRows)")
        #expect(DesignCorpus.builtRows.count == 21, "\(DesignCorpus.builtRows)")
    }

    /// Row 24: a guest signed in through the window's "Continue as Guest" on `example.org` joins Sam's Open Lounge, which
    /// lets guests join, through the window's room actions; Fabric's store holds the room under its name, unencrypted,
    /// with its guest access, Sam under his name and his welcome, and the registry holds the account as a guest's.
    @Test
    func designCorpusSeedsTheGuestRowInItsOwnScene() async throws {
        // Arrange
        let recipe = DesignTemplateRecipe.guest

        // Act
        let run = try await DesignScene.run(cloning: recipe) { scene, corpus in
            let manifest = corpus.manifest
            return (manifest, try await CorpusPresence.settledUnmet(manifest, in: corpus.session, scene: scene), await scene.everyAccountIsAGuest())
        }

        // Assert
        #expect(run.value.0.rows == [.guest])
        #expect(run.value.0.expectations[.guest]?.count == 5)
        #expect(run.value.0.parts == RowPart.made(in: .guest))
        #expect(run.value.1.isEmpty, "\(run.value.1)")
        #expect(run.value.2)
    }

    /// Row 19's "This Mac isn't verified": Noor's first device publishes her cross-signing identity before Fabric signs
    /// in through the window's form, so Fabric's own identity state is an identity that has not verified this device.
    @Test
    func designCorpusSeedsTheUnverifiedMacInItsOwnScene() async throws {
        // Arrange
        let scene = CorpusScene.unverifiedMac

        // Act
        let run = try await DesignScene.run(cloning: .unverifiedMac) { designScene, corpus in
            SeededGroup(manifest: corpus.manifest, unmet: try await CorpusPresence.settledUnmet(corpus.manifest, in: corpus.session, scene: designScene))
        }

        // Assert
        #expect(run.value.manifest.expectations == [.health: [.ownDeviceUnverified]])
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet)")
        #expect(run.value.manifest.parts == RowPart.made(in: scene))
    }

    /// Row 21: each sign-in variant through the window's sign-in form in a scene of its own (the password; OAuth 2.0
    /// native through the scripted browser and the world's authorisation server; single sign-on with both providers'
    /// pictures fetched from the world's media; registration with a token), ending with the window showing the account
    /// and the registry holding it, owned by the runtime.
    @Test(arguments: SignInVariant.allCases)
    func designCorpusSeedsEachSignInVariantInItsOwnScene(_ variant: SignInVariant) async throws {
        // Arrange
        let scene = CorpusScene.signIn(variant)

        // Act
        let run = try await DesignScene.run { designScene in
            let session = try await designScene.signIn(variant)
            let manifest = try await DesignCorpus(scene: designScene, session: session).seedSignIn(variant)
            return SeededGroup(manifest: manifest, unmet: try await CorpusPresence.unmet(manifest, in: session, scene: designScene))
        }

        // Assert
        #expect(run.value.manifest.rows == [.signInVariants])
        #expect(run.value.manifest.expectations[.signInVariants]?.count == 1)
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet)")
        #expect(run.value.manifest.parts == RowPart.made(in: scene))
    }

    /// Row 20: 3,000 rooms and 200 spaces made through `example.org`'s room creation before Fabric signs in, once per
    /// test process, into `DesignCorpusTemplate`'s `largeAccount` template; this scene is a clone of it (a fork of its
    /// worlds, a copy of its data root and Keychain, a launch and a settle, DESIGN.md 5.4 step 1) and Fabric's store in
    /// it summarises every room and every space as a space. The template is built once, before the suite's tests
    /// (`.designTemplates`): a request gives the same template without building it again. The clone reads its store as
    /// soon as the window shows the account: it waits for no live list, which the renders of row 20 wait for.
    @Test
    func designCorpusSeedsTheLargeAccountInItsOwnScene() async throws {
        // Arrange
        let template = try await DesignCorpusTemplate.template(.largeAccount)

        // Act
        let again = try await DesignCorpusTemplate.template(.largeAccount)
        let run = try await DesignScene.run(cloning: template, launch: .shown) { scene, session in
            var manifest = template.manifest
            manifest.made(.largeAccountTemplate)
            return SeededGroup(manifest: manifest, unmet: try await CorpusPresence.unmet(manifest, in: session, scene: scene))
        }

        // Assert
        #expect(again.root == template.root)
        #expect(DesignCorpusTemplate.builds[.largeAccount] == 1, "\(DesignCorpusTemplate.builds)")
        #expect(run.value.manifest.rows == [.largeAccount])
        #expect(run.value.manifest.parts == RowPart.made(in: .largeAccount), "\(run.value.manifest.parts)")
        #expect(run.value.manifest.expectations[.largeAccount]?.count == 1)
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet)")
    }

    /// Row 14's knock: over the row's Knock Club, Noor asks to join through File › Join Room's directory form, which then
    /// offers "Request sent", and Fabric's store holds her knock.
    @Test
    func designCorpusSeedsTheKnockInItsOwnScene() async throws {
        // Arrange
        let parts = [CorpusPart.row(.knock)]

        // Act
        let run = try await DesignScene.run(seeding: parts) { scene, corpus in
            let manifest = try await corpus.seedKnock()
            return SeededGroup(manifest: manifest, unmet: try await CorpusPresence.unmet(manifest, in: corpus.session, scene: scene))
        }

        // Assert
        #expect(run.value.manifest.parts == RowPart.shared(in: CorpusSelection(parts)).union(RowPart.made(in: .knock)), "\(run.value.manifest.parts)")
        #expect(run.value.manifest.expectations[.knock]?.contains { if case .knocked = $0 { true } else { false } } == true)
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet)")
    }

    /// Row 19's catch-up read from the freshness board: a clone of the catch-up template, whose Mac was closed while
    /// Release Bot posted 3,204 messages into Status Feed and the world held its syncs, launches over its store; the
    /// window's list reads catching up (the runtime feeds the board from sync, G-FRESHNESS) while the sync is held, and
    /// once the clone lets it go the sync brings the catch-up, the store holds the last message and the list reads live.
    @Test
    func designCorpusSeedsTheCatchUpInItsOwnScene() async throws {
        // Arrange
        let scene = CorpusScene.catchUp

        // Act
        let run = try await DesignScene.run(cloning: .catchUp, launch: .shown) { designScene, corpus in
            let list = corpus.session.listModel
            try await designScene.settle("the list catching up") { RenderedFreshness.catchingUp.reads(list.freshness) }
            corpus.manifest.made(.healthFromFreshness)
            try corpus.releaseCatchUp()
            try await designScene.settle("the list live after the catch-up") { list.freshness == .live }
            return SeededGroup(manifest: corpus.manifest, unmet: try await CorpusPresence.settledUnmet(corpus.manifest, in: corpus.session, scene: designScene))
        }

        // Assert
        #expect(run.value.manifest.parts.intersection(RowPart.made(in: scene)) == RowPart.made(in: scene), "\(run.value.manifest.parts)")
        #expect(run.value.unmet.isEmpty, "\(run.value.unmet)")
    }
}

/// A group's seeding: the manifest and what Fabric's store lacks of it.
struct SeededGroup {
    /// What the corpus seeded.
    let manifest: CorpusManifest
    /// The expectations the store does not meet.
    let unmet: [CorpusRow: [CorpusExpectation]]
}
