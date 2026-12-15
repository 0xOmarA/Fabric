import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The analyser over the system's own word forms (`SystemWordForms`, the system tagger), on the Mac that runs the test.
/// Written against macOS 27.2, build 26B123 (search-word-forms-apple, run 2026-11-16 18:43); each expectation names the
/// build it ran on, so a failure after a system update says which data changed.
struct AnalyzerSystemFormsTests {
    private let analyzer = SearchAnalyzer(forms: SystemWordForms())
    private var build: String { SystemWordForms().systemBuild }

    /// M12, M13: the system's tagger gives English and German forms with no language set; a word it does not know gets
    /// no form, and derived words keep their own (findings 1 to 3). Fails if the tagger's language is forced to one
    /// language or an unknown word gets itself as a form.
    @Test func systemFormsForKnownWordsAndNoneForUnknown() {
        // Arrange
        let english = "searching searched research searcher flurbing"
        let german = "Die Kinder suchten die Häuser"

        // Act
        let englishForms = analyzer.document(english).filter { $0.mark == .form }
        let germanForms = analyzer.document(german).filter { $0.mark == .form }

        // Assert
        #expect(englishForms.map(\.rendered) == ["0:form:search", "1:form:search"], "system build \(build)")
        #expect(germanForms.contains { $0.text == "haus" }, "system build \(build): \(germanForms.map(\.rendered))")
        #expect(germanForms.contains { $0.text == "kind" }, "system build \(build): \(germanForms.map(\.rendered))")
    }

    /// Reusing the automatic tagger must leave no language, text or range behind, including when a query
    /// forces a preferred language while documents are indexed.
    @Test func documentsAndQueriesAcrossLanguagesMatchFreshTaggers() async {
        // Arrange
        let languages = ["de-DE", "en-US", "fr"]
        let texts = ["Häuser", "we searched for the keys", "قريبًا", "🐾 Les enfants sont arrivés", "", "went", "子供たち", "Die Kinder suchten das Haus"]
        let shared = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages))
        let documents = texts.map { SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages)).document($0) }
        let queries = texts.map { SearchAnalyzer(forms: SystemWordForms(preferredLanguages: languages)).term($0, beginning: false) }

        // Act
        async let indexed = texts.map { shared.document($0) }
        let searched = texts.reversed().map { shared.term($0, beginning: false) }
        let tokens = await indexed

        // Assert
        #expect(tokens == documents, "system build \(build)")
        #expect(searched == queries.reversed(), "system build \(build)")
        #expect(texts.map { shared.document($0) } == documents)
    }

    /// M17, M24 with the system's real forms: the name "Ana" typed alone finds no message that only holds "an",
    /// whatever base form the tagger gives a lone "Ana" (the yardstick's q199 listed and marked "an"). Fails if a
    /// short base form reaches the index or the term again.
    @Test func aShortNameNeverFindsAShortWord() {
        // Arrange
        let document = analyzer.document("an apple a day")

        // Act
        let grade = TermMatch.grade(analyzer.term("Ana", beginning: false), in: document)

        // Assert
        #expect(grade == nil, "system build \(build)")
    }

    /// The either-side rule with the system's real forms: `Haus` typed alone finds "Häuser", although the tagger reads
    /// `Haus` alone as "Hau" (finding 4); and the owner's first report holds with real forms.
    @Test func systemFormsKeepTheEitherSideRuleAndTheFirstReport() {
        // Arrange
        let houses = analyzer.document("Wir kaufen die Häuser")
        let research = analyzer.document("the research is done")

        // Act
        let housesGrade = TermMatch.grade(analyzer.term("Haus", beginning: false), in: houses)
        let researchGrade = TermMatch.grade(analyzer.term("search", beginning: true), in: research)

        // Assert
        #expect(housesGrade == .form, "system build \(build)")
        #expect(researchGrade == nil, "system build \(build)")
    }

    /// An isolated query has no language context. Preferred languages give it the base of the past-tense form
    /// already stored by the sentence tagger. Changing preferences leaves the index tokens and revision identical.
    @Test(arguments: ["benchmarking", "bundling", "provisioning", "deprecating"])
    func anIsolatedQueryFindsTheFormAlreadyIndexed(_ typed: String) throws {
        // Arrange
        let past = ["benchmarking": "benchmarked", "bundling": "bundled", "provisioning": "provisioned", "deprecating": "deprecated"]
        let written = try #require(past[typed])
        let message = "we \(written) the old trial accounts last night"
        let writer = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: []))
        let reader = SearchAnalyzer(forms: SystemWordForms(preferredLanguages: ["en-US", "en-GB"]))
        let stored = writer.document(message)

        // Act
        let grade = TermMatch.grade(reader.term(typed, beginning: false), in: stored)

        // Assert
        #expect(grade == .form, "system build \(build)")
        #expect(stored == reader.document(message))
        #expect(writer.revision == reader.revision)
    }

    /// M14: languages the system gives no forms for (Portuguese and Russian on build 26B123) match whole words only:
    /// their words get no form tokens.
    @Test func languageWithoutFormsGetsWholeWordsOnly() {
        // Arrange
        let text = "As crianças procuram casas. Дети ищут дома."

        // Act
        let tokens = analyzer.document(text)

        // Assert
        #expect(!tokens.contains { $0.mark == .form }, "system build \(build): \(tokens.filter { $0.mark == .form }.map(\.rendered))")
        #expect(tokens.contains { $0.rendered.hasSuffix(":word:casas") })
    }

    /// The revision names this Mac's build, not the whole version string.
    @Test func revisionNamesTheSystemBuild() {
        // Arrange
        let expected = build

        // Act
        let revision = analyzer.revision

        // Assert
        #expect(revision.systemBuild == expected)
        #expect(!expected.isEmpty)
        #expect(!expected.contains("Version"), "system build \(expected)")
    }
}
