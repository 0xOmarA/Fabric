import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// Custom emoji in the message box (DESIGN.md C57 "Custom emotes in the field", C58 `:` rows, `image_packs.md`):
/// choosing a pack image in the `:` list puts one emote character in the field, which reads back as the pack image
/// with its alt text and shortcode, is sent as `<img data-mx-emoticon>` with `:shortcode:` in the plain body for clients
/// without packs, survives an edit's round trip, copies as `:shortcode:`, and loads its picture once per image. A
/// typed `:wave:` stays text. The list ends with "Custom emoji aren't encrypted, so your server can see them." only in an
/// encrypted conversation and only while it lists pack images.
@MainActor
@Suite(.scratchDirectory)
struct CustomEmoteTests {
    /// The pack image.
    nonisolated static let wave = ImagePackImage(shortcode: "wave", url: try! MxcUri("mxc://fabric.test/wave"), body: "a waving cat")

    /// The `:` suggestions of a room whose pack holds `wave`, and the emoji 👋.
    final class PackSuggestions: AutocompleteSource {
        /// The suggestions every `:` query gets.
        @concurrent func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
            [
                AutocompleteSuggestion(title: ":wave:", insertion: .emote(CustomEmoteTests.wave), leading: .packImage(CustomEmoteTests.wave.url), detail: "Party"),
                AutocompleteSuggestion(title: ":wave_hand:", insertion: .text("👋"), leading: .emoji("👋")),
            ]
        }
    }

    /// Choosing the pack image's row puts one emote character and a space in the field, and the field reads back as the
    /// emote with its alt text and shortcode.
    @Test func chosenPackImageIsOneEmoteCharacter() async {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: PackSuggestions())
        fixture.type(":wa")
        await fixture.controller.autocompleteSettled()

        // Act
        fixture.pressReturn()
        let text = fixture.controller.textView.string as NSString
        let document = fixture.controller.textView.document

        // Assert
        #expect(text.length == 2)
        #expect(document == RichDocument(blocks: [.paragraph([.customEmote(Self.wave), .text(" ")])]))
    }

    /// The sent message carries the emote as `<img data-mx-emoticon>` with its source, alt text and shortcode, and a
    /// plain body with `:wave:` for clients without packs.
    @Test func sentEmoteIsADataMxEmoticonImageWithTheShortcodeInTheBody() async throws {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: PackSuggestions())
        fixture.type(":wa")
        await fixture.controller.autocompleteSettled()
        fixture.pressReturn()
        fixture.type("hi")

        // Act
        fixture.pressReturn()
        await fixture.controller.sendsSettled()

        // Assert
        let content = try #require(fixture.sender.sent.first?.content)
        #expect(content["body"] == ":wave: hi")
        guard case .string(let html)? = content["formatted_body"] else {
            Issue.record("no formatted body: \(content)")
            return
        }
        #expect(html.contains(#"<img data-mx-emoticon src="\#(Self.wave.url.rawValue)" alt="a waving cat" title="wave" height="32">"#), "\(html)")
    }

    /// A fully typed shortcode that names no emoji is never resolved to a pack's suggestion on its own: it is sent as
    /// text.
    @Test func typedShortcodeIsNeverAutoResolved() async throws {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: PackSuggestions())
        fixture.type(":partywave:")
        await fixture.controller.autocompleteSettled()

        // Act
        fixture.controller.dismissSuggestions()
        fixture.pressReturn()
        await fixture.controller.sendsSettled()
        let content = try #require(fixture.sender.sent.first?.content)

        // Assert
        #expect(content["body"] == ":partywave:")
        #expect(content["formatted_body"] == nil)
    }

    /// A message holding an emote, loaded into the field (an edit, a draft), keeps the emote: the field reads back the
    /// same document; a picture that is not an emote is written as its alt text.
    @Test func emoteSurvivesTheFieldsRoundTrip() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let emote = RichDocument(blocks: [.paragraph([.text("hey "), .customEmote(Self.wave), .text(" there")])])
        let picture = RichDocument(blocks: [.paragraph([.inlineImage(Self.wave.url, alt: UserText("cat"), kind: .picture(.absent))])])

        // Act
        fixture.controller.textView.setDocument(emote)
        let read = fixture.controller.textView.document
        fixture.controller.textView.setDocument(picture)
        let pictureRead = fixture.controller.textView.document

        // Assert
        #expect(read == emote)
        #expect(pictureRead == RichDocument(blocks: [.paragraph([.text("cat")])]))
    }

    /// A copy of the field puts `:shortcode:` in the emote's place in the plain text.
    @Test func emoteCopiesAsItsShortcode() {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.controller.textView.setDocument(RichDocument(blocks: [.paragraph([.text("hey "), .customEmote(Self.wave)])]))

        // Act
        let plain = ComposerTextView.plainText(of: fixture.controller.textView.attributedString())

        // Assert
        #expect(plain == "hey :wave:")
    }

    /// Each image is asked for once, however many emotes of it the field holds, and only with an image source.
    @Test func emoteImagesAreAskedForOncePerImage() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let images = RecordingInlineImages(delivering: nil)
        let twice = RichDocument(blocks: [.paragraph([.customEmote(Self.wave), .text(" "), .customEmote(Self.wave)])])

        // Act
        fixture.controller.textView.setDocument(twice)
        let withoutSource = images.subscribed.count
        fixture.controller.textView.emoteImages = images
        fixture.controller.textView.setDocument(twice)
        fixture.controller.textView.loadEmoteImages()

        // Assert
        #expect(withoutSource == 0)
        #expect(images.subscribed.map(\.source) == [Self.wave.url])
        #expect(images.subscribed.map(\.kind) == [.customEmote(title: UserText("wave"))])
    }

    /// The `:` list ends with the encryption line in an encrypted conversation while it lists pack images, and not in
    /// an unencrypted one, nor for emoji alone.
    @Test func packImageLineShowsOnlyInEncryptedConversations() async {
        // Arrange
        func footer(encrypted: Bool, source: any AutocompleteSource) async -> String? {
            let fixture = ComposerControllerFixture(suggestions: source)
            fixture.controller.notEncrypted = !encrypted
            fixture.type(":wa")
            await fixture.controller.autocompleteSettled()
            return fixture.controller.autocompletePopup.footerText
        }

        // Act
        let sealed = await footer(encrypted: true, source: PackSuggestions())
        let clear = await footer(encrypted: false, source: PackSuggestions())
        let emojiOnly = await footer(encrypted: true, source: ListSuggestions(names: ["wave"]))

        // Assert
        #expect(sealed == "Custom emoji aren't encrypted, so your server can see them.")
        #expect(clear == nil)
        #expect(emojiOnly == nil)
    }

    /// The line saying custom emoji are not encrypted is never cut: in a 300 pt thread composer it wraps to a second line, and
    /// the panel grows by it; the words are laid out to wrap, never truncated.
    @Test func encryptionLineWrapsAtThePanelsWidth() {
        // Arrange
        let words = "Custom emoji aren't encrypted, so your server can see them."
        let composer = CGRect(x: 0, y: 0, width: 300, height: 120)

        // Act
        let without = SuggestionPlacement(caret: nil, composer: composer, rows: 2, commands: false, emoji: true)
        let with = SuggestionPlacement(
            caret: nil, composer: composer, rows: 2, commands: false, emoji: true,
            footerHeight: SuggestionFooter.height(of: words, width: SuggestionPlacement.panelWidth(commands: false, emoji: true, composer: composer)))
        let wide = SuggestionFooter.height(of: words, width: 2_000)
        let footer = SuggestionFooter()
        footer.show(words)

        // Assert
        #expect(without.footerHeight == 0)
        #expect(wide == 29)
        #expect(with.footerHeight > wide)
        #expect((with.frame?.height ?? 0) == (without.frame?.height ?? 0) + with.footerHeight)
        #expect(footer.label.lineBreakMode == .byWordWrapping)
        #expect(footer.label.maximumNumberOfLines == 0)
    }

    /// A pack image's row shows the image (asked for at the row's picture size) and names the pack as its detail.
    @Test func packImageRowShowsTheImageAndThePack() {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        let images = RecordingInlineImages(delivering: nil)
        popup.images = images
        let row = AutocompleteSuggestion(title: ":wave:", insertion: .emote(Self.wave), leading: .packImage(Self.wave.url), detail: "Party")

        // Act
        popup.show([row], typed: "wa", selected: 0, at: SuggestionPlacement(caret: nil, composer: nil, rows: 1, commands: false))
        let cell = popup.tableView(popup.table, viewFor: nil, row: 0) as? SuggestionCell

        // Assert
        #expect(cell?.packImage != nil)
        #expect(cell?.detail.stringValue == "Party")
        #expect(cell?.pressTarget.read() == ":wave:, Party")
        #expect(images.subscribed.map(\.source) == [Self.wave.url])
    }

    /// Query text changes keep the same result and image subscription when the suggestion stays visible.
    @Test func theSamePackSuggestionKeepsItsLoadedPictureWhileTyping() throws {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        let bitmap = try GalleryRenderer.blankBitmap(size: CGSize(width: 16, height: 16))
        let picture = try #require(bitmap.cgImage)
        let images = RecordingInlineImages(delivering: picture)
        popup.images = images
        let row = AutocompleteSuggestion(title: ":wave:", insertion: .emote(Self.wave), leading: .packImage(Self.wave.url), detail: "Pack")
        let placement = SuggestionPlacement(caret: nil, composer: CGRect(x: 0, y: 0, width: 600, height: 80), rows: 1, commands: false)
        popup.show([row], typed: "w", selected: 0, at: placement)
        let firstBefore = try checkedRow(0, of: popup.table.numberOfRows, "autocomplete before typing")
        let before = try #require(popup.table.view(atColumn: 0, row: firstBefore, makeIfNecessary: true) as? SuggestionCell)

        // Act
        popup.show([row], typed: "wa", selected: 0, at: placement)
        let firstAfter = try checkedRow(0, of: popup.table.numberOfRows, "autocomplete after typing")
        let after = try #require(popup.table.view(atColumn: 0, row: firstAfter, makeIfNecessary: true) as? SuggestionCell)
        let releasesWhileShown = images.released.count
        popup.close()

        // Assert
        #expect(before === after && after.typed == "wa")
        #expect(after.packImage?.image === picture)
        #expect(images.subscribed.count == 1 && releasesWhileShown == 0 && images.released.count == 1)
    }

    /// VoiceOver reads an emote in the field by its description: the text Accessibility reads carries, at the emote's
    /// character, an image element labelled with the emote's alt text.
    @Test func voiceOverReadsTheEmoteByItsDescription() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        view.setDocument(RichDocument(blocks: [.paragraph([.text("hey "), .customEmote(Self.wave)])]))
        let range = NSRange(location: 0, length: (view.string as NSString).length)

        // Act
        let read = try #require(view.accessibilityAttributedString(for: range))
        let runs = try AttributedString(read, including: \.emoteAccessibility).runs
        let labels = runs.compactMap { $0.emoteAttachmentLabel }

        // Assert
        #expect(labels == ["a waving cat"])
        #expect(read.string == "hey \u{FFFC}")
    }
}

/// `AXAttachment`, read as the label of the element it carries (the test's reading of what VoiceOver gets).
nonisolated enum EmoteAccessibilityAttachment: ObjectiveCConvertibleAttributedStringKey {
    /// The element's label.
    typealias Value = String
    /// The element.
    typealias ObjectiveCValue = NSObject
    /// `AXAttachment`.
    static let name = "AXAttachment"

    /// Never written.
    static func objectiveCValue(for value: String) throws -> NSObject {
        NSString(string: value)
    }

    /// The label of the element.
    static func value(for object: NSObject) throws -> String {
        (object as? NSAccessibilityElement)?.accessibilityLabel() ?? ""
    }
}

extension AttributeScopes {
    /// The accessibility attachment of an emote.
    nonisolated struct EmoteAccessibilityAttributes: AttributeScope {
        /// `AXAttachment`.
        let emoteAttachmentLabel: EmoteAccessibilityAttachment
    }

    /// The scope.
    nonisolated var emoteAccessibility: EmoteAccessibilityAttributes.Type {
        EmoteAccessibilityAttributes.self
    }
}

extension AttributeDynamicLookup {
    /// Dynamic member lookup for the scope.
    nonisolated subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.EmoteAccessibilityAttributes, T>) -> T {
        self[T.self]
    }
}
