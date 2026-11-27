import AppKit
import Testing

@testable import FabricUI

/// A question whose title runs past two lines shows the whole sentence (V1N-11, V1N-15): the title takes the lines it
/// needs and the sheet grows, never cutting the sentence mid-way with no ellipsis.
@MainActor
struct SheetTitleWholeTests {
    /// The verify and look-up questions' titles, at the prompt's width, are drawn in full.
    @Test(arguments: [
        "Verifying @maker:example.org starts a direct chat with them and sends a verification request.",
        "This link points to a conversation on chat.example.org that you are not in. Look it up?",
    ])
    func aLongTitleIsShownWhole(title: String) throws {
        // Arrange
        let prompt = PromptSheet(question: PromptQuestion(title: title, detail: "", confirm: "Continue", cancel: "Cancel"))
        let window = SheetPointerTests.laidOut(prompt.window)
        defer { window.close() }
        let sheet = try #require(prompt.sheet)
        let label = sheet.titleLabel

        // Act
        let needed = label.attributedStringValue.boundingRect(
            with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height.rounded(.up)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: label.font ?? .systemFont(ofSize: 22))
        let lines = Int((label.frame.height / lineHeight).rounded())

        // Assert
        #expect(label.frame.height + 0.5 >= needed, "title \(label.frame.height) pt tall needs \(needed) pt")
        #expect(lines >= 3, "\(lines) lines")
        #expect(label.stringValue == title)
    }
}
