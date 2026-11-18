import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The search file's index end to end: `SearchFileModule`'s tables over the FTS5 bridge, rows written with
/// `SearchTextColumns`, queries planned by `MatchPlan`, each match's grade and positions read back through
/// `fabric_instances` (search engine options 4.5; spec R4, R5, M9, M11, M12, M18).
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
        // "cafe open", written without accents
        (7, [word(0, "cafe"), word(1, "open")], roomA),
        // "東京都庁": each character and the pair it starts (M20)
        (8, cjk(["東", "京", "都", "庁"], from: 0), roomA),
        // "tokyoへ行く": a Latin word, then a Japanese run
        (9, [word(0, "tokyo")] + cjk(["へ", "行", "く"], from: 1), roomA),
        // "京都"
        (10, cjk(["京", "都"], from: 0), roomA),
        // "caña": an accented word beginning as "cafe" does
        (11, [word(0, "cana"), IndexToken(position: 0, mark: .accented, text: "caña")], roomA),
    ]

    /// A run of Chinese or Japanese characters as the analyser indexes it: each character, and the pair it starts.
    private static func cjk(_ characters: [String], from start: Int32) -> [IndexToken] {
        characters.indices.flatMap { index -> [IndexToken] in
            let position = start + Int32(index)
            let single = IndexToken(position: position, mark: .cjkCharacter, text: characters[index])
            guard index + 1 < characters.count else {
                return [single]
            }
            return [single, IndexToken(position: position, mark: .cjkPair, text: characters[index] + characters[index + 1])]
        }
    }

    /// One alternative of a query term or part.
    private static func alternative(_ mark: TokenMark, _ text: String, _ grade: MatchGrade, beginning: Bool = false) -> TermAlternative {
        TermAlternative(token: IndexToken(position: 0, mark: mark, text: text), beginning: beginning, grade: grade)
    }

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

    /// A query of terms, Most Relevant.
    /// A query of clauses, Most Relevant: each clause a requirement, each field group one, each exclusion one.
    private static func query(
        _ clauses: [EngineClause], excluding: [EngineClause] = [], fields: [[FieldToken]] = []
    ) -> EngineQuery {
        let positive = clauses.map { EngineRequirement(anyOf: [EngineCondition(excluded: false, clause: $0)]) }
        let groups = fields.map { group in EngineRequirement(anyOf: group.map { EngineCondition(excluded: false, clause: .field($0)) }) }
        let excluded = excluding.map { EngineRequirement(anyOf: [EngineCondition(excluded: true, clause: $0)]) }
        return EngineQuery(requirements: positive + groups + excluded, keys: nil, order: .mostRelevant)
    }

    /// R5's classes, as the reader's ranking scores them.
    enum Closeness: Int {
        case apart = 0
        case withinEightAnyOrder = 3
        case withinEightInOrder = 4
        case adjacentInOrder = 6
    }

    /// One row as the reader's ranking reads it: each text requirement's grade (nil where it matched no text) and
    /// positions, the weakest grade and the closeness.
    struct Evaluated: Equatable {
        /// Each requirement's best grade.
        let grades: [MatchGrade?]
        /// Each requirement's matched positions, ascending (a probe's alone are not positions).
        let positions: [[Int32]]
        /// The weakest requirement's grade.
        let quality: MatchGrade?
        /// R5's class.
        let closeness: Closeness
    }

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

    /// The search file with `rows` written in their order, as a batch writes them.
    private static func searchFile(named name: String, rows: [(Int64, [IndexToken], RoomId)]) throws -> SQLiteConnection {
        let path = try TestScratch.newFolder(named: name).appending(path: "search.sqlite").path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
        for (key, tokens, room) in rows {
            try write(key, tokens, room, on: connection)
        }
        return connection
    }

    /// Writes one row of `search_text`.
    private static func write(_ key: Int64, _ tokens: [IndexToken], _ room: RoomId, on connection: SQLiteConnection) throws {
        let insert = try connection.prepareUncached("INSERT INTO search_text(rowid, t, f) VALUES (?1, ?2, ?3)")
        try insert.bind(.integer(key), at: 1)
        try insert.bind(.text(SearchTextColumns.text(tokens)), at: 2)
        try insert.bind(.text(SearchTextColumns.fields([.conversation(room)])), at: 3)
        _ = try insert.step()
    }

    /// Deletes one row of `search_text` (contentless, with deletes).
    private static func delete(_ key: Int64, on connection: SQLiteConnection) throws {
        let delete = try connection.prepareUncached("DELETE FROM search_text WHERE rowid = ?1")
        try delete.bind(.integer(key), at: 1)
        _ = try delete.step()
    }

    /// Every row `query` matches, as the reader's plan and ranking read it.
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
            var positions = [Set<Int32>](repeating: [], count: plan.textRequirements)
            for instance in instances where plan.phrases[instance.phrase].effect != .capsAccent {
                if case .text(let requirement) = plan.phrases[instance.phrase].role {
                    positions[requirement].insert(Int32(instance.offset))
                }
            }
            let grades = ranking.requirementGrades(instances).map { $0 > 0 ? MatchGrade(rawValue: $0) : nil }
            matches[key] = Evaluated(
                grades: grades, positions: positions.map { $0.sorted() }, quality: grades.contains(nil) ? nil : grades.compactMap(\.self).min(),
                closeness: Closeness(rawValue: ranking.closeness(instances)) ?? .apart)
        }
        return matches
    }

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
        #expect(deployed[1]?.grades == [.folded])
        #expect(deployed[2]?.grades == [.form])
        #expect(deployed[2]?.positions == [[0]])
        #expect(deployed[6]?.grades == [.folded])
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
        #expect(matches[1]?.closeness == .adjacentInOrder)
        #expect(matches[2]?.closeness == .withinEightInOrder)
        #expect(matches[2]?.quality == .form)
        #expect(matches[6]?.closeness == .withinEightAnyOrder)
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
        #expect(part[3]?.grades == [.part])
        #expect(whole[3]?.grades == [.folded])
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
        #expect(withAccent[4]?.grades == [.accented])
        #expect(withoutAccent[4]?.grades == [.folded])
    }

    /// A Chinese or Japanese term of three characters or more, and a Latin word followed by a kana particle, match as
    /// phrases of their parts at grade 9 (M20), parts that have no `.word` alternative taking their first alternative;
    /// so does a quoted phrase holding such a term. "京都" alone holds no "東京都". Fails if the plan built its phrase
    /// from `.word` alternatives only (none of these would match anything).
    @Test func chineseJapaneseAndMixedTermsMatchAsPhrases() throws {
        // Arrange
        let file = try Self.searchFile()
        let tokyoMetropolis = AnalyzedTerm(
            alternatives: [],
            parts: [
                [Self.alternative(.cjkPair, "東京", .folded)], [Self.alternative(.cjkPair, "京都", .folded)],
                [Self.alternative(.cjkCharacter, "都", .folded)],
            ])
        let towardTokyo = AnalyzedTerm(
            alternatives: [],
            parts: [
                [Self.alternative(.word, "tokyo", .folded), Self.alternative(.part, "tokyo", .part)],
                [Self.alternative(.cjkCharacter, "へ", .folded)],
            ])
        let office = AnalyzedTerm(alternatives: [Self.alternative(.cjkCharacter, "庁", .folded)], parts: [])

        // Act
        let metropolis = try Self.run(Self.query([.term(tokyoMetropolis)]), on: file)
        let toward = try Self.run(Self.query([.term(towardTokyo)]), on: file)
        let quoted = try Self.run(Self.query([.phrase([tokyoMetropolis, office])]), on: file)

        // Assert
        #expect(Set(metropolis.keys) == [8])
        #expect(metropolis[8]?.grades == [.folded])
        #expect(Set(toward.keys) == [9])
        #expect(toward[9]?.grades == [.folded])
        #expect(Set(quoted.keys) == [8])
        #expect(quoted[8]?.positions == [[0]])
    }

    /// A word typed without accents grades 10 where the message writes it the same way and 9 where the message
    /// accents it, through the analyser's accent probe (an `.accented` beginning alternative), which caps the grade at
    /// its position at 9 and never matches by itself: "caña" begins as the probe does and holds no "cafe". Fails if the
    /// probe did not cap (both rows would grade 10), or if it widened the match set (row 11 would be found).
    @Test func accentProbeCapsTheAccentedSpellingAndFindsNothingAlone() throws {
        // Arrange
        let file = try Self.searchFile()
        let typed = AnalyzedTerm(
            alternatives: [
                Self.alternative(.word, "cafe", .accented), Self.alternative(.form, "cafe", .form),
                Self.alternative(.accented, "ca", .folded, beginning: true), Self.alternative(.part, "cafe", .part),
            ],
            parts: [])

        // Act
        let matches = try Self.run(Self.query([.term(typed)]), on: file)
        let excluded = try Self.run(Self.query([.term(Self.term("open"))], excluding: [.term(typed)]), on: file)

        // Assert
        #expect(Set(matches.keys) == [4, 7])
        #expect(matches[7]?.grades == [.accented])
        #expect(matches[4]?.grades == [.folded])
        #expect(Set(excluded.keys).isEmpty)
    }

    /// A file written live (each message as it came, an edit replacing its original's tokens, a redacted message
    /// written and then deleted, merges between) answers every query exactly as one written by the move (each message
    /// once, at its final text, newest first), rows, grades, positions and closeness alike (search-spec-proposal.md#the-search-engine-contract 5).
    /// Fails if the order rows were written in, a replaced row's old tokens, or a deleted row left anything a query reads.
    @Test func aFileWrittenLiveAnswersAsAMovedOne() throws {
        // Arrange
        let edited: (Int64, [IndexToken], RoomId) = (1, [Self.word(0, "deploy"), Self.word(1, "draft")], Self.roomA)
        let redacted: (Int64, [IndexToken], RoomId) = (12, [Self.word(0, "deploy"), Self.word(1, "secret")], Self.roomB)
        let live = try Self.searchFile(named: "live", rows: [edited] + Self.rows.filter { $0.0 != 1 } + [redacted])
        try live.execute("INSERT INTO search_text(search_text, rank) VALUES ('merge', 2)")
        try Self.delete(1, on: live)
        try Self.write(1, checked(0, of: Self.rows, "the fixture's rows").1, Self.roomA, on: live)
        try Self.delete(12, on: live)
        try live.execute("INSERT INTO search_text(search_text, rank) VALUES ('merge', 2)")
        let moved = try Self.searchFile(named: "moved", rows: Self.rows.reversed())
        let deploy = Self.term("deploy", also: [(.form, "deploy", .form)])
        let plan = Self.term("plan", also: [(.form, "plan", .form)])
        let queries = [
            Self.query([.term(deploy)]), Self.query([.term(deploy), .term(plan)]), Self.query([.term(Self.term("draft"))]),
            Self.query([.term(Self.term("secret"))]), Self.query([.phrase([Self.term("deploy"), Self.term("plan")])]),
            Self.query([.term(deploy)], fields: [[.conversation(Self.roomB)]]),
        ]

        // Act
        let liveAnswers = try queries.map { try Self.run($0, on: live) }
        let movedAnswers = try queries.map { try Self.run($0, on: moved) }

        // Assert
        #expect(liveAnswers == movedAnswers)
        #expect(liveAnswers[0].count == 3)
        #expect(liveAnswers[2].isEmpty)
        #expect(liveAnswers[3].isEmpty)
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
