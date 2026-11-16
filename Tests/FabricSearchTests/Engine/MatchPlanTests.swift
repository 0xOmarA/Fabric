import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch

/// The search file's index end to end: `SearchFileModule`'s tables over the FTS5 bridge, rows written with
/// `SearchTextColumns`, queries planned by `MatchPlan`, each match's grade and positions read back through
/// `fabric_instances` and scored by the reader's `RelevanceRanking` (search engine options 4.5; spec R4, R5, M9, M11,
/// M12, M18).
@Suite(.scratchDirectory)
struct MatchPlanTests {
    /// Conversation `a`.
    private static let roomA = TestIDs.room("a")
    /// Conversation `b`.
    private static let roomB = TestIDs.room("b")

    /// The rows every test reads: document key → (tokens, conversation).
    private static let rows: [(Int64, [IndexToken], RoomId)] = [
        // "deploy plan for friday"
        (1, [word(0, "deploy"), word(1, "plan"), word(2, "for"), word(3, "friday")], roomA),
        // "deploying the planned fix": forms at the words' positions
        (2, [word(0, "deploying"), form(0, "deploy"), word(1, "the"), word(2, "planned"), form(2, "plan"), word(3, "fix")],
         roomB),
        // "snake_case rules": the compound's parts are words with a part mark at their positions
        (3, [word(0, "snake"), part(0, "snake"), word(1, "case"), part(1, "case"), word(2, "rules")], roomA),
        // "café open": the accented spelling beside the folded word
        (4, [word(0, "cafe"), IndexToken(position: 0, mark: .accented, text: "café"), word(1, "open")], roomA),
        // "research notes"
        (5, [word(0, "research"), word(1, "notes")], roomA),
        // "plan to deploy"
        (6, [word(0, "plan"), word(1, "to"), word(2, "deploy")], roomA),
    ]

    /// A word token.
    private static func word(_ position: Int32, _ text: String) -> IndexToken {
        IndexToken(position: position, mark: .word, text: text)
    }

    /// A form token at a word's position.
    private static func form(_ position: Int32, _ text: String) -> IndexToken {
        IndexToken(position: position, mark: .form, text: text)
    }

    /// A compound-part mark at a word's position.
    private static func part(_ position: Int32, _ text: String) -> IndexToken {
        IndexToken(position: position, mark: .part, text: text)
    }

    /// A query term: the word (grade 9) and its other spellings with their grades.
    private static func term(_ text: String, also: [(TokenMark, String, MatchGrade)] = []) -> AnalyzedTerm {
        let alternatives = [TermAlternative(token: word(0, text), beginning: false, grade: .folded)]
            + also.map { TermAlternative(token: IndexToken(position: 0, mark: $0.0, text: $0.1), beginning: false, grade: $0.2) }
        return AnalyzedTerm(alternatives: alternatives, parts: [])
    }

    /// A query of terms, Most Relevant: each clause a requirement, each field group one, each exclusion one.
    private static func query(
        _ clauses: [EngineClause], excluding: [EngineClause] = [], fields: [[FieldToken]] = []
    ) -> EngineQuery {
        let positive = clauses.map { EngineRequirement(anyOf: [EngineCondition(excluded: false, clause: $0)]) }
        let groups = fields.map { group in EngineRequirement(anyOf: group.map { EngineCondition(excluded: false, clause: .field($0)) }) }
        let excluded = excluding.map { EngineRequirement(anyOf: [EngineCondition(excluded: true, clause: $0)]) }
        return EngineQuery(requirements: positive + groups + excluded, keys: nil, order: .mostRelevant)
    }

    /// One row's grade and closeness as the reader scores them, and each text requirement's positions.
    struct Evaluated: Equatable {
        /// The weakest requirement's grade.
        let quality: MatchGrade?
        /// R5's points: 6, 4, 3 or 0.
        let closeness: Int
        /// Each text requirement's matched positions, ascending.
        let positions: [[Int]]
    }

    /// The search file with every row, its connection carrying the bridge.
    private static func searchFile() throws -> SQLiteConnection {
        let path = try TestScratch.newFolder(named: "search-file").appending(path: "search.sqlite")
            .path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
        for (key, tokens, room) in rows {
            let insert = try connection.prepareUncached("INSERT INTO search_text(rowid, t, f) VALUES (?1, ?2, ?3)")
            try insert.bind(.integer(key), at: 1)
            try insert.bind(.text(SearchTextColumns.text(tokens)), at: 2)
            try insert.bind(.text(SearchTextColumns.fields([.conversation(room)])), at: 3)
            _ = try insert.step()
        }
        return connection
    }

    /// Every row `query` matches, with its evaluated grade, closeness and positions.
    private static func run(_ query: EngineQuery, on connection: SQLiteConnection) throws -> [Int64: Evaluated] {
        guard let plan = MatchPlan(query) else {
            return [:]
        }
        let ranking = RelevanceRanking(plan: plan, use: UseFacts(me: TestIDs.user("@me:fabric.test"), usedConversations: [], people: []), rankedAt: 0)
        let select = try connection.prepareUncached(
            "SELECT rowid, fabric_instances(search_text) FROM search_text WHERE search_text MATCH ?1 ORDER BY rowid DESC")
        try select.bind(.text(plan.expression), at: 1)
        var matches: [Int64: Evaluated] = [:]
        while try select.step() == .row {
            guard case .integer(let key) = select.column(at: 0) else {
                continue
            }
            var blob: [UInt8] = []
            if case .blob(let bytes) = select.column(at: 1) {
                blob = bytes
            }
            let instances = plan.instances(try MatchInstances(blob: blob))
            var positions = [[Int]](repeating: [], count: plan.textRequirements)
            for instance in instances {
                if case .text(let requirement) = plan.phrases[instance.phrase].role {
                    positions[requirement].append(instance.offset)
                }
            }
            matches[key] = Evaluated(
                quality: MatchGrade(rawValue: ranking.quality(instances)), closeness: ranking.closeness(instances),
                positions: positions.map { Array(Set($0)).sorted() })
        }
        return matches
    }

    /// The word as written grades 9 and its form, found at the word's own position, grades 7; "research" never
    /// matches `search`. Fails if a form were graded like the word, if a form token took a position of its own, or
    /// if a term matched inside a word (the owner's first report).
    @Test func wholeWordOutranksItsForm() throws {
        // Arrange
        let file = try Self.searchFile()
        let deploy = Self.term("deploy", also: [(.form, "deploy", .form)])
        let search = Self.term("search", also: [(.form, "search", .form)])

        // Act
        let deployed = try Self.run(Self.query([.term(deploy)]), on: file)
        let searched = try Self.run(Self.query([.term(search)]), on: file)

        // Assert
        #expect(deployed[1]?.quality == .folded)
        #expect(deployed[2]?.quality == .form)
        #expect(deployed[2]?.positions == [[0]])
        #expect(deployed[6]?.quality == .folded)
        #expect(Set(deployed.keys) == [1, 2, 6])
        #expect(searched.isEmpty)
    }

    /// Closeness from stored positions (R5): adjacent in order 6, within eight in order 4, within eight in any
    /// order 3. Fails if colocated forms shifted later positions ("planned" would not be at 2), or if order were
    /// ignored (row 6 would equal row 2).
    @Test func closenessComesFromPositions() throws {
        // Arrange
        let file = try Self.searchFile()
        let deploy = Self.term("deploy", also: [(.form, "deploy", .form)])
        let plan = Self.term("plan", also: [(.form, "plan", .form)])

        // Act
        let matches = try Self.run(Self.query([.term(deploy), .term(plan)]), on: file)

        // Assert
        #expect(matches[1]?.closeness == 6)
        #expect(matches[2]?.closeness == 4)
        #expect(matches[2]?.quality == .form)
        #expect(matches[6]?.closeness == 3)
    }

    /// A word that is part of a compound grades 8 (M11), and the compound typed whole matches its parts in order as
    /// a phrase at grade 9 (M9). Fails if the part mark did not cap the grade, or if a compound term had no phrase.
    @Test func compoundPartsGradeBelowWholeWords() throws {
        // Arrange
        let file = try Self.searchFile()
        let snake = Self.term("snake", also: [(.part, "snake", .part)])
        let compound = AnalyzedTerm(
            alternatives: [],
            parts: [
                [TermAlternative(token: Self.word(0, "snake"), beginning: false, grade: .folded)],
                [TermAlternative(token: Self.word(0, "case"), beginning: false, grade: .folded)],
            ])

        // Act
        let part = try Self.run(Self.query([.term(snake)]), on: file)
        let whole = try Self.run(Self.query([.term(compound)]), on: file)

        // Assert
        #expect(part[3]?.quality == .part)
        #expect(whole[3]?.quality == .folded)
        #expect(Set(whole.keys) == [3])
    }

    /// A typed accent the message also has grades 10, the folded match 9 (M18). Fails if the accented spelling were
    /// not at the word's position or not graded above the folded word.
    @Test func sameAccentsOutrankFolded() throws {
        // Arrange
        let file = try Self.searchFile()
        let accented = Self.term("cafe", also: [(.accented, "café", .accented)])
        let plain = Self.term("cafe")

        // Act
        let withAccent = try Self.run(Self.query([.term(accented)]), on: file)
        let withoutAccent = try Self.run(Self.query([.term(plain)]), on: file)

        // Assert
        #expect(withAccent[4]?.quality == .accented)
        #expect(withoutAccent[4]?.quality == .folded)
    }

    /// Exclusions and field groups decide the set inside the index: `-friday` drops row 1, `in:` conversation b keeps
    /// row 2 only. Fails if NOT or the field column were ignored.
    @Test func exclusionsAndFieldsNarrowInsideTheIndex() throws {
        // Arrange
        let file = try Self.searchFile()
        let deploy = Self.term("deploy", also: [(.form, "deploy", .form)])

        // Act
        let excluded = try Self.run(Self.query([.term(deploy)], excluding: [.term(Self.term("friday"))]), on: file)
        let filtered = try Self.run(Self.query([.term(deploy)], fields: [[.conversation(Self.roomB)]]), on: file)

        // Assert
        #expect(Set(excluded.keys) == [2, 6])
        #expect(Set(filtered.keys) == [2])
    }

    /// No typed text becomes FTS5 syntax (SEARCH-03): a term holding quotes, `OR`, `*` and a column filter is one
    /// quoted token that matches nothing. Fails if quotes were not doubled (FTS5 would report a syntax error).
    @Test func typedSyntaxIsOnlyEverAToken() throws {
        // Arrange
        let file = try Self.searchFile()
        let hostile = Self.term("a\" OR t : deploy * \"")

        // Act
        let matches = try Self.run(Self.query([.term(hostile)]), on: file)

        // Assert
        #expect(matches.isEmpty)
    }

    /// The writer's column text refuses positions with a gap, which FTS5 would close up and so shift every later
    /// position. Fails if the gap were written.
    @Test func columnTextRefusesAGapInPositions() throws {
        // Arrange
        let tokens = [Self.word(0, "a"), Self.word(2, "c")]

        // Act
        let failure = #expect(throws: SearchTextColumnError.self) {
            _ = try SearchTextColumns.text(tokens)
        }

        // Assert
        #expect(failure == .positionsNotDense(expected: 1, found: 2))
    }
}
