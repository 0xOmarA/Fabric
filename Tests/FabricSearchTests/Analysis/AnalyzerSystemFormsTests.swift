import Testing

@testable import FabricSearch

/// Installed language data varies by Mac. The table-driven tests cover specific
/// inflections. Exercise tagger reuse and actual queries here.
struct AnalyzerSystemFormsTests {
    private let analyzer = SearchAnalyzer(forms: SystemWordForms())

    /// Reusing the automatic tagger must leave no language, text or range behind, including when a query
    /// forces a preferred language while documents are indexed.
    @Test func documentsAndQueriesAcrossLanguagesMatchFreshTaggers() async {
        let languages = ["de-DE", "en-US", "fr"]
        let texts = ["Häuser", "we searched for the keys", "قريبًا", "🐾 Les enfants sont arrivés", "", "went", "子供たち", "Die Kinder suchten das Haus"]
        let shared = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages))
        let documents = texts.map { SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages)).document($0) }
        let queries = texts.map { SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages)).term($0, beginning: false) }

        async let indexed = texts.map { shared.document($0) }
        let searched = texts.reversed().map { shared.term($0, beginning: false) }
        let tokens = await indexed

        #expect(tokens == documents)
        #expect(searched == queries.reversed())
        #expect(texts.map { shared.document($0) } == documents)
    }

    /// M17, M24 with the system's real forms: the name "Ana" typed alone finds no message that only holds "an",
    /// whatever base form the tagger gives a lone "Ana" (the yardstick's q199 listed and marked "an"). Fails if a
    /// short base form reaches the index or the term again.
    @Test func aShortNameNeverFindsAShortWord() {
        let document = analyzer.document("an apple a day")

        let grade = TermMatch.grade(analyzer.term("Ana", beginning: false), in: document)

        #expect(grade == nil)
    }

    /// An isolated query has no language context. Preferred languages give it the base of the past-tense form
    /// already stored by the sentence tagger. Changing preferences leaves the index tokens and revision identical.
    @Test(arguments: ["benchmarking", "bundling", "provisioning", "deprecating"])
    func anIsolatedQueryFindsTheFormAlreadyIndexed(_ typed: String) throws {
        let past = ["benchmarking": "benchmarked", "bundling": "bundled", "provisioning": "provisioned", "deprecating": "deprecated"]
        let written = try #require(past[typed])
        let message = "we \(written) the old trial accounts last night"
        let writer = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: []))
        let reader = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: ["en-US", "en-GB"]))
        let stored = writer.document(message)

        let grade = TermMatch.grade(reader.term(typed, beginning: false), in: stored)

        #expect(grade == .form)
        #expect(stored == reader.document(message))
        #expect(writer.revision == reader.revision)
    }
}
