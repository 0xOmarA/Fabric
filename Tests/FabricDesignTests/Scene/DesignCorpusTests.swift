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
    /// How many store facts each built row records when seeded whole: a row that silently stops seeding part of its
    /// table (a dropped reaction, a room no longer made) changes its count. Row 4's is the sum of its parts'.
    static let expectationCounts: [CorpusRow: Int] = [
        .cast: 14, .aliceDirect: 6, .bobDirect: 7, .polls: 5, .glassExperiments: 5, .community: 7, .spaces: 21, .invites: 3, .tags: 11, .accountData: 4,
        .upgrade: 1, .announcements: 2, .knock: 1, .undecryptable: 1, .delays: 2, .health: 4, .heldRooms: 4,
    ]

    /// Row 4's facts by part: the room, its encryption, Ben's name and the six peer messages of the conversation; the
    /// thread, the twelve reactions, the edits, the replies, the location, the pins and the laptop's message; the
    /// thirteen photos and files and the reaction on Ben's image.
    static let designReviewCounts: [DesignReviewPart: Int] = [.conversation: 9, .relations: 18, .files: 14]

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
        .group("delays", [.row(.delays)]),
        .group("federation", [.row(.federation)]),
        .group("health", [.row(.health)]),
        .group("undecryptable", [.row(.undecryptable)]),
    ]

    /// Every row the corpus builds reaches Fabric's store: rooms under their names, encryption as each row says, the DMs
    /// listed as direct, every person under their own name with the photographed people's photos, the peers' messages,
    /// relations, polls, photos, files and sticker decrypted by Fabric's device, Noor's own sends, reactions, Hide Alerts
    /// and recent emoji and the refused send, the enabled sticker pack, spaces and invites with their photos, removals
    /// and bans, the upgrade's successor and the read-only room's power levels, and the directory's listings on the
    /// world; the corpus's settle fails at rest when any expectation is still unmet, so a render can never pass on
    /// absent data. Each group of parts seeds in a scene of its own, with what it builds on, and records exactly its
    /// rows' counts. The coverage case checks, without a scene, that each of 5.2's 24 rows is built, built in a scene
    /// of its own, or owed with an owner for every part it lacks, and that the groups seed every built row and each
    /// of row 4's parts.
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
            let covered = Set(DesignCorpus.builtRows).union(DesignCorpus.ownSceneRows)
            let uncovered = Set(CorpusRow.allCases).subtracting(covered).filter { row in !DesignCorpus.owedRows[row, default: []].contains(where: \.isWholeRow) }
            #expect(uncovered.sorted() == [], "rows neither built nor owed")
            #expect(DesignCorpus.owedRows.values.allSatisfy { !$0.isEmpty }, "\(DesignCorpus.owedRows)")
            let grouped = Self.cases.reduce(into: Set<CorpusPart>()) { $0.formUnion($1.parts) }
            let seededRows = CorpusSelection(Array(grouped)).rows
            #expect(Set(DesignCorpus.builtRows).subtracting(seededRows).sorted() == [], "built rows no group seeds")
            #expect(Set(DesignReviewPart.allCases.map(CorpusPart.designReview)).subtracting(grouped).isEmpty, "\(grouped)")
            #expect(DesignCorpus.builtRows.count == 19, "\(DesignCorpus.builtRows)")
        case .group:
            let seeded = try #require(run)
            #expect(seeded.manifest.rows == selection.rows.sorted(), "\(seeded.manifest.rows)")
            #expect(seeded.unmet.isEmpty, "\(seeded.unmet)")
            #expect(seeded.manifest.expectations.mapValues(\.count) == Self.counts(of: selection), "\(seeded.manifest.expectations.mapValues(\.count))")
            #expect(seeded.manifest.selections == Self.selections(of: selection), "\(seeded.manifest.selections)")
        }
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
            return (manifest, try await CorpusPresence.unmet(manifest, in: session, scene: scene), await scene.everyAccountIsAGuest())
        }

        // Assert
        #expect(run.value.0.rows == [.guest])
        #expect(run.value.0.expectations[.guest]?.count == 5)
        #expect(run.value.1.isEmpty, "\(run.value.1)")
        #expect(run.value.2)
    }

    /// The case's parts seeded in a scene of their own; nothing for the coverage case.
    static func seeded(_ seedCase: CorpusSeedCase) async throws -> SeededGroup? {
        guard case .group(_, let parts) = seedCase else {
            return nil
        }
        let run = try await DesignScene.run(storage: .needed(by: parts)) { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: parts)
            return SeededGroup(manifest: manifest, unmet: try await CorpusPresence.unmet(manifest, in: session, scene: scene))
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
        return Dictionary(grouping: states, by: \.row).mapValues { $0.map(\.selection) }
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
