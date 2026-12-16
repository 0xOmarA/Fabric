import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The analyser against the search file's own parts (branch `search-store-v3`): its tokens become column text through
/// `SearchTextColumns` (dense positions, no empty token, no separator), go into `search_text` through the FTS5 bridge,
/// and the analyser's terms are matched by `MatchPlan`, graded as the reader will grade them. Fails if the analyser cut
/// a token the search file refuses, or a term the plan cannot match as the spec says.
@Suite(.scratchDirectory)
struct AnalyzerSearchFileTests {
    private static let analyzer = SearchAnalyzer(forms: TableWordForms.standard)

    /// The messages every end-to-end test reads: document key → text.
    private static let messages: [(Int64, String)] = [
        (1, "the research is done"), (2, "Search results"), (3, "use snake_case"), (4, "a snake"), (5, "die Häuser"),
        (6, "un café"), (7, "全文検索のテスト"), (8, "deploy plan"), (9, "deploying the planned fix"), (10, "a cafe"),
        (11, "une école"),
    ]

    /// A search file holding `messages`, each analysed and written as its column text.
    private static func searchFile() throws -> SQLiteConnection {
        let path = try TestScratch.newFolder(named: "search-file").appending(path: "search.sqlite").path(percentEncoded: false)
        let connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
        let room = TestIDs.room("a")
        for (key, text) in messages {
            let insert = try connection.prepareUncached("INSERT INTO search_text(rowid, t, f) VALUES (?1, ?2, ?3)")
            try insert.bind(.integer(key), at: 1)
            try insert.bind(.text(SearchTextColumns.text(analyzer.document(text))), at: 2)
            try insert.bind(.text(SearchTextColumns.fields([.conversation(room)])), at: 3)
            _ = try insert.step()
        }
        return connection
    }

    /// The best grade of every message `typed` finds, through the match plan.
    private static func found(_ typed: String, beginning: Bool = false, in file: SQLiteConnection) throws -> [Int64: MatchGrade] {
        let query = EngineQuery(
            requirements: [EngineRequirement(anyOf: [EngineCondition(excluded: false, clause: .term(analyzer.term(typed, beginning: beginning)))])],
            keys: nil, order: .mostRelevant)
        guard let plan = MatchPlan(query) else {
            return [:]
        }
        let ranking = RelevanceRanking(plan: plan, use: UseFacts(me: TestIDs.user("@me:fabric.test"), usedConversations: [], people: []), rankedAt: 0)
        let select = try file.prepareUncached(
            "SELECT rowid, fabric_instances(search_text) FROM search_text WHERE search_text MATCH ?1 ORDER BY rowid DESC")
        try select.bind(.text(plan.expression), at: 1)
        var grades: [Int64: MatchGrade] = [:]
        while try select.step() == .row {
            guard case .integer(let key) = select.column(at: 0) else {
                continue
            }
            var blob: [UInt8] = []
            if case .blob(let bytes) = select.column(at: 1) {
                blob = bytes
            }
            let instances = plan.instances(try MatchInstances(blob: blob))
            if let best = ranking.requirementGrades(instances).first, best > 0, let grade = MatchGrade(rawValue: best) {
                grades[key] = grade
            }
        }
        return grades
    }

    /// Over 800 random mixed-script texts, the analyser's tokens always become column text: positions dense from 0, no
    /// empty token, no U+001D or U+001F. Fails if a word that folds to nothing leaves a gap or a control character
    /// reaches a token.
    @Test func analysedTokensAlwaysBecomeColumnText() {
        // Arrange
        var generator = SplitMix64(seed: 0xC011)
        let texts = (0..<800).map { _ in AnalysisCorpus.text(using: &generator) }
            + ["a\u{1F}b\u{1D}c", "x \u{301} y", "\u{1F}", "ok\u{0}go"]

        // Act
        let refused = texts.filter { text in
            (try? SearchTextColumns.text(Self.analyzer.document(text))) == nil
        }

        // Assert
        #expect(refused.isEmpty, "\(refused.prefix(3).map(\.debugDescription))")
    }

    /// The owner's first report end to end: `search` finds "Search results" (as written, 10) and never "the research is
    /// done", typed whole or while typing. Fails if the index or the plan matched inside a word.
    @Test func searchNeverFindsResearchInTheSearchFile() throws {
        // Arrange
        let file = try Self.searchFile()

        // Act
        let whole = try Self.found("search", in: file)
        let typing = try Self.found("search", beginning: true, in: file)

        // Assert
        #expect(whole == [2: .accented])
        #expect(typing == [2: .accented])
    }

    /// M9, M11 end to end: `snake` finds the standalone word as written at 10 and the compound's part at 8; `snake_case` typed whole
    /// finds the compound as the phrase of its words, every word as written, at 10. Fails if the part mark did not cap the grade
    /// or the compound were not the phrase of its words.
    @Test func compoundPartsAndWholeCompoundsInTheSearchFile() throws {
        // Arrange
        let file = try Self.searchFile()

        // Act
        let part = try Self.found("snake", in: file)
        let compound = try Self.found("snake_case", in: file)

        // Assert
        #expect(part == [3: .part, 4: .accented])
        #expect(compound == [3: .accented])
    }

    /// M12 and the either-side rule end to end: `deploy` finds itself as written at 10 and "deploying" at 7; `Haus` finds "Häuser"
    /// through the message word's form although the forms read `Haus` alone as "Hau". Fails if forms sat at a position
    /// of their own or were compared form against form only.
    @Test func formsMatchEitherSideInTheSearchFile() throws {
        // Arrange
        let file = try Self.searchFile()

        // Act
        let deploy = try Self.found("deploy", in: file)
        let house = try Self.found("Haus", in: file)

        // Assert
        #expect(deploy == [8: .accented, 9: .form])
        #expect(house == [5: .form])
    }

    /// M18 and M20 end to end: each spelling finds itself at 10 and the other at 9, both ways, also with the accent on
    /// the first letter (`ecole`, `école`); `検索` finds the Japanese text by its pair and `全文検索` by the phrase of
    /// its pairs. Fails if the accented token or the probe did not meet at the word's position, the probe matched by
    /// itself, or a term of more than two characters were not the phrase of its pairs.
    @Test func accentsAndCharacterPairsInTheSearchFile() throws {
        // Arrange
        let file = try Self.searchFile()

        // Act
        let spellings = try ["café", "cafe", "école", "ecole"].map { try Self.found($0, in: file) }
        let pair = try Self.found("検索", in: file)
        let phrase = try Self.found("全文検索", in: file)

        // Assert
        #expect(spellings == [
            [6: .accented, 10: .folded], [6: .folded, 10: .accented], [11: .accented], [11: .folded],
        ])
        #expect(pair == [7: .folded])
        #expect(phrase == [7: .folded])
    }
}
