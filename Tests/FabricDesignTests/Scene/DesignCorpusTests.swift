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
    /// How many store facts each built row records when seeded whole: a row that silently stops seeding part of its
    /// table (a dropped reaction, a room no longer made) changes its count. Row 4's is the sum of its parts'.
    static let expectationCounts: [CorpusRow: Int] = [
        .cast: 14, .aliceDirect: 7, .bobDirect: 8, .polls: 5, .glassExperiments: 5, .community: 7, .spaces: 27, .invites: 3, .tags: 11, .accountData: 4,
        .upgrade: 1, .announcements: 3, .knock: 1, .undecryptable: 2, .priyaDirect: 7, .delays: 3, .health: 4, .heldRooms: 4, .calls: 3,
    ]

    /// The parts owed to packages outside W14.17, pinned so a part that silently stops being built (and is moved here)
    /// shows in this list's diff.
    static let owedParts: [RowPart: CorpusOwner] = [
        .userTagThroughFabric: .setTag, .uploadProgressDrawn: .uploadProgress, .federationRoomTrouble: .serverTrouble,
    ]

    /// Row 4's facts by part: the room, its encryption, Ben's name and the six peer messages of the conversation; the
    /// thread, the twelve reactions, the edits, the replies, the location, the pins and the laptop's message; the
    /// thirteen photos and files and the reaction on Ben's image.
    static let designReviewCounts: [DesignReviewPart: Int] = [.conversation: 9, .relations: 20, .files: 14]

    /// The cases: the corpus's coverage, then each group of parts in a scene of its own.
    nonisolated static let cases: [CorpusSeedCase] = [
        .coverage,
        .group("cast", [.row(.cast)]),
        .group("alice-direct", [.row(.aliceDirect)]),
        .group("bob-direct", [.row(.bobDirect)]),
        .group("design-review-conversation", [.designReview(.conversation)]),
        .group("design-review-relations", [.designReview(.relations)]),
        .group("design-review-files", [.designReview(.files)]),
        .group("polls", [.row(.polls)]),
        .group("glass-experiments", [.row(.glassExperiments)]),
        .group("community", [.row(.community)]),
        .group("spaces", [.row(.spaces)]),
        .group("tags", [.row(.tags)]),
        .group("invites-and-held-rooms", [.row(.invites), .row(.heldRooms)]),
        .group("account-data", [.row(.accountData)]),
        .group("upgrade-announcements-knock", [.row(.upgrade), .row(.announcements), .row(.knock)]),
        .group("priya-direct", [.row(.priyaDirect)]),
        .group("delays", [.row(.delays)]),
        .group("federation", [.row(.federation)]),
        .group("health", [.row(.health)]),
        .group("undecryptable", [.row(.undecryptable)]),
        .group("calls", [.row(.calls)]),
    ]

    /// Every row the corpus builds reaches Fabric's store: rooms under their names, encryption as each row says, the DMs
    /// listed as direct, every person under their own name with the photographed people's photos, the peers' messages,
    /// relations, polls, photos, files and sticker decrypted by Fabric's device, Noor's own sends, reactions, Hide Alerts
    /// and recent emoji and the refused send, the enabled sticker pack, spaces and invites with their photos, removals
    /// and bans, the upgrade's successor and the read-only room's power levels, and the directory's listings on the
    /// world; the corpus's settle fails at rest when any expectation is still unmet, so a render can never pass on
    /// absent data. Each group of parts seeds in a scene of its own, with what it builds on, and records exactly its
    /// rows' counts and exactly the shared parts of what it seeded (`RowPart.shared(in:)`), so a part claimed as built
    /// that no step makes fails its group. The coverage case checks, without a scene, part by part: every one of 5.2's
    /// 24 rows has parts; every part is made by the shared corpus, by a scene of its own, or owed with its owner (the
    /// owed ones exactly `owedParts`); the rows with shared parts are exactly the built rows; and the groups seed every
    /// shared part.
    @Test(arguments: DesignCorpusTests.cases)
    func designCorpusSeedsEveryListedState(_ seedCase: CorpusSeedCase) async throws {
        // Arrange
        let parts = seedCase.parts
        let selection = CorpusSelection(parts)

        // Act
        let run = try await Self.seeded(seedCase)

        // Assert
        switch seedCase {
        case .coverage:
            let rowsWithParts = Set(RowPart.allCases.map(\.row))
            #expect(Set(CorpusRow.allCases).subtracting(rowsWithParts).sorted() == [], "rows without parts")
            let owed = RowPart.allCases.reduce(into: [RowPart: CorpusOwner]()) { owed, part in
                if case .owed(let owner) = part.coverage {
                    owed[part] = owner
                }
            }
            #expect(owed == Self.owedParts, "\(owed)")
            #expect(Set(owed.values).isSubset(of: Set(CorpusOwner.allCases)), "\(owed)")
            #expect(!owed.values.contains { $0.builtInto == "W14.17b" }, "parts W14.17b still owes: \(owed)")
            let shared = Set(RowPart.allCases.filter { $0.coverage == .shared })
            #expect(Set(shared.map(\.row)) == Set(DesignCorpus.builtRows), "rows with shared parts against the built rows")
            let ownScene = RowPart.allCases.filter { if case .ownScene = $0.coverage { true } else { false } }
            #expect(Set(DesignCorpus.ownSceneRows).isSubset(of: Set(ownScene.map(\.row))), "\(DesignCorpus.ownSceneRows)")
            let grouped = Self.cases.reduce(into: Set<CorpusPart>()) { $0.formUnion($1.parts) }
            #expect(RowPart.shared(in: CorpusSelection(Array(grouped))) == shared, "shared parts no group seeds")
            #expect(Set(DesignReviewPart.allCases.map(CorpusPart.designReview)).subtracting(grouped).isEmpty, "\(grouped)")
            #expect(DesignCorpus.builtRows.count == 21, "\(DesignCorpus.builtRows)")
        case .group:
            let seeded = try #require(run)
            #expect(seeded.manifest.rows == selection.rows.sorted(), "\(seeded.manifest.rows)")
            #expect(seeded.unmet.isEmpty, "\(seeded.unmet)")
            #expect(seeded.manifest.expectations.mapValues(\.count) == Self.counts(of: selection), "\(seeded.manifest.expectations.mapValues(\.count))")
            #expect(seeded.manifest.selections == Self.selections(of: selection), "\(seeded.manifest.selections)")
            let parts = RowPart.shared(in: selection)
            #expect(seeded.manifest.parts == parts, "made \(seeded.manifest.parts.subtracting(parts).sorted()), not made \(parts.subtracting(seeded.manifest.parts).sorted())")
        }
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

    /// The case's parts seeded in a scene of their own; nothing for the coverage case.
    static func seeded(_ seedCase: CorpusSeedCase) async throws -> SeededGroup? {
        guard case .group(_, let parts) = seedCase else {
            return nil
        }
        /* A clone of the parts' template: the seeding ran once in the template's scene, which fails when the store
           lacks an expectation at rest; the clone reads them again over the cloned store. Row 19's soft logout leaves the
           account signed out softly, so the clone waits for the window, not a live list. */
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: parts), launch: .shown) { scene, corpus in
            SeededGroup(manifest: corpus.manifest, unmet: try await CorpusPresence.settledUnmet(corpus.manifest, in: corpus.session, scene: scene))
        }
        return run.value
    }

    /// The facts each row of `selection` records: the whole row's count, or for row 4 its selected parts' sum; a
    /// render-time row with no data in the store (row 18) records none.
    static func counts(of selection: CorpusSelection) -> [CorpusRow: Int] {
        Dictionary(uniqueKeysWithValues: selection.rows.filter { $0 == .designReview || expectationCounts[$0] != nil }.map { row in
            let count = row == .designReview ? selection.designReview.map { designReviewCounts[$0, default: 0] }.reduce(0, +) : expectationCounts[row, default: 0]
            return (row, count)
        })
    }

    /// The states the window must select for each render-time row of `selection`, in the order the corpus enters them.
    static func selections(of selection: CorpusSelection) -> [CorpusRow: [CorpusWindowState]] {
        let states = CorpusState.allCases.filter { selection.rows.contains($0.row) }
        var selections = Dictionary(grouping: states, by: \.row).mapValues { $0.map(\.selection) }
        if selection.rows.contains(.calls) {
            selections[.calls] = [.callConnected, .callRinging]
        }
        return selections
    }
}

/// One case of `designCorpusSeedsEveryListedState`.
enum CorpusSeedCase: Sendable, CustomTestStringConvertible {
    /// The pure check that every row is built, in a scene of its own, or owed, and that the groups seed every built row.
    case coverage
    /// A group of parts seeded in a scene of its own.
    case group(String, [CorpusPart])

    /// The parts the case seeds; none for the coverage case.
    var parts: [CorpusPart] {
        switch self {
        case .coverage: []
        case .group(_, let parts): parts
        }
    }

    /// The case, for the test report.
    var testDescription: String {
        switch self {
        case .coverage: "coverage"
        case .group(let name, _): name
        }
    }
}

/// A group's seeding: the manifest and what Fabric's store lacks of it.
struct SeededGroup {
    /// What the corpus seeded.
    let manifest: CorpusManifest
    /// The expectations the store does not meet.
    let unmet: [CorpusRow: [CorpusExpectation]]
}
