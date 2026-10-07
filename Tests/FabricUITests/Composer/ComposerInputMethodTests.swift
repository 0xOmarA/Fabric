import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Composer rule 1 (ES 1.8.6, C103): while an input method has marked text, the composer interprets no command,
/// mutates nothing and reacts to nothing; what the input method finally commits is exactly what is sent.
@MainActor
@Suite
struct ComposerInputMethodTests {
    /// One input-method session: the calls an input method makes and what the composer must hold meanwhile.
    struct Composition: Sendable, CustomTestStringConvertible {
        /// The scenario's name.
        let name: String
        /// Text committed before the session.
        let before: String
        /// Marked texts in order, each replacing the last.
        let marks: [String]
        /// The range the first mark replaces (the accent picker marks the letter already typed).
        let markReplaces: NSRange?
        /// The composer's text after each mark.
        let whileMarked: [String]
        /// What the input method commits.
        let commit: String
        /// The composer's text after the commit.
        let committed: String

        /// The scenario's name in test output.
        var testDescription: String { name }
    }

    /// The C103 scenarios: Japanese conversion, Korean jamo, pinyin candidates after a Markdown delimiter, a dead key
    /// and the accent picker.
    nonisolated static let compositions: [Composition] = [
        Composition(
            name: "Japanese conversion", before: "", marks: ["に", "にほ", "にほん", "日本"], markReplaces: nil,
            whileMarked: ["に", "にほ", "にほん", "日本"], commit: "日本", committed: "日本"),
        Composition(
            name: "Korean jamo", before: "", marks: ["ㅎ", "하", "한"], markReplaces: nil, whileMarked: ["ㅎ", "하", "한"], commit: "한",
            committed: "한"),
        Composition(
            name: "pinyin candidates", before: "*a", marks: ["n", "ni", "nihao", "*"], markReplaces: nil,
            whileMarked: ["*an", "*ani", "*anihao", "*a*"], commit: "你好", committed: "*a你好"),
        Composition(
            name: "dead-key acute plus e", before: "caf", marks: ["´"], markReplaces: nil, whileMarked: ["caf´"], commit: "é",
            committed: "café"),
        Composition(
            name: "accent picker", before: "cafe", marks: ["e"], markReplaces: NSRange(location: 3, length: 1), whileMarked: ["cafe"],
            commit: "é", committed: "café"),
    ]

    /// During every composition nothing is sent, no shortcut or reaction runs and the storage holds exactly the text
    /// before plus the marked text; after the commit the composer holds the committed text, and Return sends it.
    @Test(arguments: compositions)
    func imeCompositionIsNeverSentOrTransformed(_ composition: Composition) {
        // Arrange
        let harness = ComposerHarness()
        harness.type(composition.before)
        let commitsBefore = harness.actions.commits
        var texts: [String] = []
        var formats: [RichDocument] = []

        // Act
        for (index, mark) in composition.marks.enumerated() {
            let range = index == 0 ? composition.markReplaces : nil
            harness.mark(mark, replacing: range ?? NSRange(location: NSNotFound, length: 0))
            texts.append(harness.text)
            formats.append(harness.view.document)
        }
        let markedWhileComposing = harness.view.hasMarkedText()
        let reactionsWhileComposing = harness.actions.commits - commitsBefore
        harness.commit(composition.commit)
        let committed = harness.text
        harness.pressReturn()

        // Assert
        #expect(texts == composition.whileMarked)
        #expect(formats == composition.whileMarked.map { RichDocument(blocks: [.paragraph([.text($0)])]) })
        #expect(markedWhileComposing)
        #expect(reactionsWhileComposing == 0)
        #expect(committed == composition.committed)
        #expect(harness.actions.sends == [composition.committed])
    }

    /// Return while text is marked commits the composition as it stands and sends nothing.
    @Test func returnDuringMarkedTextCommitsAndDoesNotSend() {
        // Arrange
        let harness = ComposerHarness()
        harness.type("おはよう ")
        harness.mark("にほん")

        // Act
        harness.pressReturn()

        // Assert
        #expect(harness.actions.sends.isEmpty)
        #expect(!harness.view.hasMarkedText())
        #expect(harness.text == "おはよう にほん")
    }
}
