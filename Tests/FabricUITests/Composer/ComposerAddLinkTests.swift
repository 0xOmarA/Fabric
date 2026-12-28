import AppKit
import FabricRichText
import FabricUI
import Testing

/// Add Link in the message box (Slack's Add link): the prompt starts with the selected words, and its answer puts a link
/// with those words, or the words typed instead, in the selection's place, or at the caret; what follows the link is
/// typed unlinked.
@MainActor
struct ComposerAddLinkTests {
    static let address = "https://example.org/x"

    /// The message box's HTML, as a send serialises it.
    static func html(of view: ComposerTextView) -> String {
        HTMLSerializer.html(ComposerSerializer.document(from: view.attributedString()))
    }

    /// The selected words are offered as the link's text; answered unchanged, they become the link, the caret goes after
    /// it and the next word typed is not part of it.
    @Test func selectedWordsBecomeTheLink() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "site")
        let cell = try #require(ComposerFormattingRow.items.firstIndex(of: .link))

        surface.formattingRow.cells[cell].performClick(nil)
        fixture.type(" now")

        #expect(fixture.prompts.asked == ["link:site"])
        #expect(view.string == "see site now")
        #expect(Self.html(of: view) == "see <a href=\"https://example.org/x\">site</a> now")
    }

    /// Other words typed in the prompt replace the selection, linked.
    @Test func wordsTypedInThePromptReplaceTheSelection() throws {
        let fixture = ComposerControllerFixture()
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "the site")

        view.insertComposerLink(nil)

        #expect(view.string == "see the site")
        #expect(Self.html(of: view) == "see <a href=\"https://example.org/x\">the site</a>")
        #expect(view.selectedRange() == NSRange(location: 12, length: 0))
    }

    /// With nothing selected the prompt starts empty and the link goes in at the caret; with no words typed it shows its
    /// address.
    @Test func linkWithoutSelectionGoesInAtTheCaret() throws {
        let fixture = ComposerControllerFixture()
        fixture.type("go ")
        let view = fixture.controller.textView
        fixture.prompts.link = .link(try LinkURL(Self.address), text: "")

        view.insertComposerLink(nil)

        #expect(fixture.prompts.asked == ["link:"])
        #expect(view.string == "go https://example.org/x")
        #expect(Self.html(of: view) == "go <a href=\"https://example.org/x\">https://example.org/x</a>")
    }

    @Test func cancelledPromptChangesNothing() {
        let fixture = ComposerControllerFixture()
        fixture.type("see site")
        let view = fixture.controller.textView
        view.setSelectedRange(NSRange(location: 4, length: 4))

        view.insertComposerLink(nil)

        #expect(view.string == "see site")
        #expect(Self.html(of: view) == "see site")
    }

    @Test func editingInsideOneLinkKeepsOneDestinationAcrossStyles() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 415)
        let view = fixture.controller.textView
        let label = "<strong>Gate</strong> <em>2</em>"
        let next = try LinkURL("https://example.org/east")
        view.setDocument(RichContent.document(html: "🚉 <a href=\"\(Self.address)\">\(label)</a>."))
        let caret = NSRange(location: 5, length: 0)
        view.setSelectedRange(caret)
        view.insertComposerLink(nil)
        #expect(fixture.prompts.asked == ["link:Gate 2"])
        #expect(fixture.prompts.existingLink == Self.address)
        #expect(view.selectedRange() == caret)

        view.setSelectedRange(NSRange(location: 3, length: 4))
        fixture.prompts.link = .link(next, text: "Gate 2")
        let menu = surface.formattingRow.moreMenu()
        let edit = try #require(menu.items.firstIndex { $0.title.hasPrefix("Edit Link…") })
        menu.performActionForItem(at: edit)
        #expect(Self.html(of: view) == "🚉 <a href=\"\(next.rawValue)\">\(label)</a>.")
        #expect(view.selectedRange() == NSRange(location: 9, length: 0))

        view.setSelectedRange(caret)
        fixture.prompts.link = .remove
        view.insertComposerLink(nil)
        #expect(Self.html(of: view) == "🚉 \(label).")
        #expect(view.selectedRange() == NSRange(location: 3, length: 6))
    }

    @Test func aBoundaryOrMixedSelectionNeverSilentlyExpands() {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.setDocument(RichContent.document(html: "A<a href=\"\(Self.address)\">one</a><a href=\"https://example.org/two\">two</a>."))
        for location in [1, 4, 7] {
            view.setSelectedRange(NSRange(location: location, length: 0))
            view.insertComposerLink(nil)
            #expect(fixture.prompts.existingLink == nil)
        }
        view.setSelectedRange(NSRange(location: 2, length: 4))
        view.insertComposerLink(nil)
        #expect(fixture.prompts.asked.last == "link:netw")
        #expect(fixture.prompts.existingLink == nil)
    }

    @Test func editingAPastedAddressUpdatesTheChipAndItsDestination() throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        let next = try LinkURL("https://example.org/east")
        view.setDocument(RichContent.document(html: "<a href=\"\(Self.address)\">\(Self.address)</a>"))
        let chip = NSRange(location: 0, length: 1)
        view.setSelectedRange(chip)
        fixture.prompts.link = .link(next, text: Self.address)
        view.insertComposerLink(nil)
        #expect(fixture.prompts.existingLink == Self.address)
        #expect(Self.html(of: view) == "<a href=\"\(next.rawValue)\">\(next.rawValue)</a>")
        view.setSelectedRange(chip)
        fixture.prompts.link = .remove
        view.insertComposerLink(nil)
        #expect(view.string == next.rawValue)
        #expect(Self.html(of: view) == next.rawValue)
    }

    @Test func pastingOverPartOfALabelUndoesToTheOriginalSelection() throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        view.paste(.plain("[Gate 2](\(Self.address))"), changeCount: 1)
        let part = NSRange(location: 1, length: 2)
        keyboard.select(part)
        view.paste(.plain("https://example.org/east"), changeCount: 2)
        #expect(Self.html(of: view) == "<a href=\"https://example.org/east\">Gate 2</a>")
        view.undoManager?.undo()
        #expect(view.selectedRange() == part)
        #expect(Self.html(of: view) == "<a href=\"\(Self.address)\">Gate 2</a>")
        view.undoManager?.redo()
        #expect(view.selectedRange() == NSRange(location: 0, length: 6))
    }

    @Test(arguments: ["https://example.org/west", "west@example.org", "https://example.org/west/file", "https://west.example.org/page", "people@west.example.org"])
    func correctingATypedAddressChangesTheDestination(_ original: String) throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        let address = original.replacingOccurrences(of: "west", with: "east")
        let prefix = original.contains("@") ? "mailto:" : ""
        keyboard.type("Use \(original) today")
        let before = Self.html(of: view)
        #expect(before.contains("href=\"\(prefix + original)\""))
        let replaced = (view.string as NSString).range(of: "west")
        keyboard.select(replaced)
        keyboard.type("east")
        let caret = NSRange(location: NSMaxRange(replaced), length: 0)
        #expect(view.selectedRange() == caret)
        let html = Self.html(of: view)
        #expect(html == "Use <a href=\"\(prefix + address)\">\(address)</a> today")
        #expect(keyboard.sent.body == "Use \(address) today")
        view.undoManager?.undo()
        #expect(Self.html(of: view) == before)
        #expect(view.selectedRange() == caret)
        view.undoManager?.redo()
        #expect(Self.html(of: view) == html)
        #expect(view.selectedRange() == caret)
    }

    @Test func aPastedCorrectionKeepsTheAddressTogetherAcrossStyles() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        keyboard.type("🚚 https://example.org/west today ")
        keyboard.select((view.string as NSString).range(of: "example"))
        view.applyFormat(.bold, sender: nil)
        keyboard.select((view.string as NSString).range(of: "west"))
        view.paste(.plain("east"), changeCount: 42)
        let html = Self.html(of: view)
        #expect(html.contains("<a href=\"https://example.org/east\">https://<strong>example</strong>.org/east</a>"))
        #expect(!html.contains("west"))
        view.undoManager?.undo()
        #expect(Self.html(of: view).contains("href=\"https://example.org/west\""))
    }

    @Test func typingInANamedLinkLeavesItsDestinationAlone() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        view.paste(.plain("[Saturday guide](https://example.org/west)"), changeCount: 1)
        keyboard.select(NSRange(location: 3, length: 0))
        keyboard.type("x")
        #expect(Self.html(of: view) == "<a href=\"https://example.org/west\">Satxurday guide</a>")
    }

    @Test func deletingInsideAnAddressTracksUndoAndRedo() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        keyboard.type("https://example.org/bookss ")
        let before = Self.html(of: view)
        keyboard.select(NSRange(location: view.string.utf16.count - 1, length: 0))
        keyboard.press(.backspace)
        let after = Self.html(of: view)
        #expect(after.contains("href=\"https://example.org/books\""))
        view.undoManager?.undo()
        #expect(Self.html(of: view) == before)
        view.undoManager?.redo()
        #expect(Self.html(of: view) == after)
    }

    @Test func removingTheSchemeDoesNotLeaveAnInvisibleDestination() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        keyboard.type("See https://example.org/path tomorrow")
        keyboard.select((view.string as NSString).range(of: "https://"))
        keyboard.press(.backspace)
        #expect(Self.html(of: view) == "See example.org/path tomorrow")
        view.undoManager?.undo()
        #expect(Self.html(of: view) == "See <a href=\"https://example.org/path\">https://example.org/path</a> tomorrow")
    }

    @Test func restoredEmailAndExplicitAddressFollowCorrections() throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        keyboard.type("Contact west@example.org for details")
        view.setDocument(view.document)
        keyboard.select((view.string as NSString).range(of: "west"))
        keyboard.type("east")
        #expect(Self.html(of: view) == "Contact <a href=\"mailto:east@example.org\">east@example.org</a> for details")

        keyboard.caretToEnd()
        keyboard.type(" ")
        view.insertLink(try LinkURL("https://example.org/west"), text: "", replacing: view.selectedRange())
        keyboard.select((view.string as NSString).range(of: "west"))
        keyboard.type("east")
        #expect(Self.html(of: view).hasSuffix("<a href=\"https://example.org/east\">https://example.org/east</a>"))
    }

    @Test func anInputMethodCanCommitInsideAnAddress() {
        let harness = ComposerHarness()
        harness.type("Use https://example.org/west/page tomorrow")
        let commits = harness.actions.commits
        harness.mark("ea", replacing: (harness.text as NSString).range(of: "west"))
        harness.mark("eas")
        #expect(harness.view.hasMarkedText())
        #expect(harness.actions.commits == commits)
        harness.commit("east")
        #expect(harness.text == "Use https://example.org/east/page tomorrow")
        #expect(Self.html(of: harness.view).contains("href=\"https://example.org/east/page\""))
    }

    @Test func linkingMixedParagraphsKeepsTheirStructureAndRedoCaret() throws {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        view.paste(.plain("Intro\n\n> Quote\n\n- next\n- last"), changeCount: 1)
        let range = NSRange(location: 0, length: view.string.utf16.count)
        keyboard.select(range)
        let original = keyboard.document

        view.insertLink(try LinkURL(Self.address), text: view.string, replacing: range)
        let linked = Self.html(of: view)
        view.undoManager?.undo()
        let restored = keyboard.document
        let selection = view.selectedRange()
        view.undoManager?.redo()
        let after = view.selectedRange()
        keyboard.type("!")

        #expect(linked.contains("<blockquote><a "))
        #expect(linked.contains("<ul><li><a "))
        #expect(restored == original)
        #expect(selection == range)
        #expect(after == NSRange(location: NSMaxRange(range), length: 0))
        #expect(Self.html(of: view).contains("last</a>!</li>"))
    }

    @Test func codeDoesNotOfferFormattingThatWouldDisappearOnSend() {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.paste(.plain("```js\nx = 5;\n```"), changeCount: 1)
        view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))

        view.toggleComposerUnderline(nil)
        view.toggleComposerInlineCode(nil)
        view.insertComposerLink(nil)

        #expect(fixture.prompts.asked.isEmpty)
        #expect(view.formatsCoveringSelection() == [.codeBlock])
    }

    @Test func typingInsideAndAfterALinkTemporarilyDisplayedAsCode() {
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        let view = keyboard.view
        view.paste(.plain("[site](\(Self.address))"), changeCount: 1)
        keyboard.select(NSRange(location: 0, length: 4))
        view.toggleComposerCodeBlock(nil)

        keyboard.select(NSRange(location: 1, length: 0))
        keyboard.type("u")
        keyboard.caretToEnd()
        keyboard.type("!")
        let code = Self.html(of: view)
        keyboard.select(NSRange(location: 0, length: 6))
        view.toggleComposerCodeBlock(nil)

        #expect(code == "<pre><code>suite!</code></pre>")
        #expect(Self.html(of: view) == "<a href=\"\(Self.address)\">suite</a>!")
    }
}
