import AppKit
import FabricRichText
import FabricUI
import Testing

/// Add Link in the message box (Slack's Add link): the prompt starts with the selected words, and its answer puts a link
/// with those words, or the words typed instead, in the selection's place, or at the caret; what follows the link is
/// typed unlinked.
@MainActor
struct ComposerAddLinkTests {
    /// The address the tests link to.
    static let address = "https://example.org/x"

    /// The message box's HTML, as a send serialises it.
    static func html(of view: ComposerTextView) -> String {
        HTMLSerializer.html(ComposerSerializer.document(from: view.attributedString()))
    }

    /// The selected words are offered as the link's text; answered unchanged, they become the link, the caret goes after
    /// it and the next word typed is not part of it.
    @Test func selectedWordsBecomeTheLink() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "site")
        let cell = try #require(ComposerFormattingRow.items.firstIndex(of: .link))

        // Act
        surface.formattingRow.cells[cell].performClick(nil)
        fixture.type(" now")

        // Assert
        #expect(fixture.prompts.asked == ["link:site"])
        #expect(view.string == "see site now")
        #expect(Self.html(of: view) == "see <a href=\"https://example.org/x\">site</a> now")
    }

    /// Other words typed in the prompt replace the selection, linked.
    @Test func wordsTypedInThePromptReplaceTheSelection() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "the site")

        // Act
        view.insertComposerLink(nil)

        // Assert
        #expect(view.string == "see the site")
        #expect(Self.html(of: view) == "see <a href=\"https://example.org/x\">the site</a>")
        #expect(view.selectedRange() == NSRange(location: 12, length: 0))
    }

    /// With nothing selected the prompt starts empty and the link goes in at the caret; with no words typed it shows its
    /// address.
    @Test func linkWithoutSelectionGoesInAtTheCaret() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("go ")
        let view = fixture.controller.textView
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "")

        // Act
        view.insertComposerLink(nil)

        // Assert
        #expect(fixture.prompts.asked == ["link:"])
        #expect(view.string == "go https://example.org/x")
        #expect(Self.html(of: view) == "go <a href=\"https://example.org/x\">https://example.org/x</a>")
    }

    /// A cancelled prompt changes nothing.
    @Test func cancelledPromptChangesNothing() {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))

        // Act
        view.insertComposerLink(nil)

        // Assert
        #expect(view.string == "see site")
        #expect(Self.html(of: view) == "see site")
    }
}
