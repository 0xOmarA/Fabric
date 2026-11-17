import FabricCore
import Testing

@testable import FabricSearch

/// The analyser's contract with the writer (`SearchAnalyzing`): an analyser that only cuts a message into tokens still
/// answers `analyzedDocument(_:)`, with those tokens and no cut; an analyser that stops early says where.
struct AnalyzerContractTests {
    /// An analyser without its own `analyzedDocument(_:)` reports a whole message: its tokens, and no cut. Fails if the
    /// default invented a cut, so the writer would record a whole message as searchable only in part, or lost tokens.
    @Test func analyserWithoutCutsReportsWholeMessages() {
        // Arrange
        let analyzer = TokensOnlyAnalyzer()

        // Act
        let document = analyzer.analyzedDocument(UserText("two words"))

        // Assert
        #expect(document == AnalyzedDocument(tokens: analyzer.document(UserText("two words")), cut: []))
        #expect(document.tokens.count == 2)
    }

    /// An analyser that stops early reports its cut through the contract, not only through its own type. Fails if the
    /// contract's default hid an implementation's cut.
    @Test func analyserThatStopsEarlyReportsItsCut() {
        // Arrange
        let analyzer: any SearchAnalyzing = CuttingAnalyzer()

        // Act
        let document = analyzer.analyzedDocument(UserText("long"))

        // Assert
        #expect(document.cut == [.textTooLong])
    }
}

/// An analyser that only cuts text into one word token per space-separated word.
private struct TokensOnlyAnalyzer: SearchAnalyzing {
    /// A fixed revision.
    var revision: AnalyzerRevision { AnalyzerRevision(fabric: 0, systemBuild: "test") }

    /// One word token per space-separated word.
    func document(_ text: UserText) -> [IndexToken] {
        text.revealForDisplay().split(separator: " ").enumerated().map { offset, word in
            IndexToken(position: Int32(offset), mark: .word, text: String(word))
        }
    }

    /// No alternatives.
    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        AnalyzedTerm(alternatives: [], parts: [])
    }
}

/// An analyser that always says it read only the beginning of the text.
private struct CuttingAnalyzer: SearchAnalyzing {
    /// A fixed revision.
    var revision: AnalyzerRevision { AnalyzerRevision(fabric: 0, systemBuild: "test") }

    /// No tokens.
    func document(_ text: UserText) -> [IndexToken] {
        []
    }

    /// No alternatives.
    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        AnalyzedTerm(alternatives: [], parts: [])
    }

    /// No tokens, cut because the text was too long.
    func analyzedDocument(_ text: UserText) -> AnalyzedDocument {
        AnalyzedDocument(tokens: [], cut: [.textTooLong])
    }
}
