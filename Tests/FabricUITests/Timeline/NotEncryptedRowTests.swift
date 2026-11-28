import AppKit
import FabricCore
import FabricRichText
import FabricStrings
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// A message that arrived in clear in an encrypted conversation (`AuthenticityMark.sentInClear`; the lead's decision of
/// 2026-11-16): its name row draws `shield.slash` and "Not encrypted" in `failure`, a tooltip over them says "This
/// message was sent without encryption." (or that the edit was ignored), VoiceOver hears "not encrypted" with that sentence for help, and the room
/// list's preview starts "Not encrypted: ". A clear message of an unencrypted conversation draws none of it.
@MainActor
struct NotEncryptedRowTests {
    /// The message.
    static let event = try! EventId("$clear:example.org")

    /// A first-of-run message row from Bob with `authenticity`.
    static func row(_ authenticity: AuthenticityMark) throws -> TimelineItem {
        let header = EventHeader(
            event: event, sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: authenticity)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "wire it now"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(item))
    }

    /// A row context of the main timeline.
    static var context: TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
    }

    /// The marked row draws the red glyph and words after the time with the message's sentence for its tooltip; the
    /// ignored edit's tooltip says the edit was ignored; an unmarked clear row draws neither.
    @Test(arguments: [
        (AuthenticityMark.sentInClear(.message), "This message was sent without encryption."),
        (.sentInClear(.ignoredEdit), "This edit was sent without encryption and was ignored."),
    ])
    func theMarkedRowDrawsTheRedMarkWithItsSentence(_ mark: AuthenticityMark, sentence: String) throws {
        // Arrange
        let marked = try Self.row(mark)
        let plain = try Self.row(.notEncrypted)

        // Act
        let drawing = TimelineRowLines.drawing(for: marked, width: 900, height: 80, context: Self.context, reveal: .resting)
        let unmarked = TimelineRowLines.drawing(for: plain, width: 900, height: 80, context: Self.context, reveal: .resting)

        // Assert
        let glyph = drawing.marks.first { if case .symbol(.shieldSlash, _, _, .failure) = $0.shape { true } else { false } }
        let words = drawing.lines.first { $0.text == "Not encrypted" }
        let time = try #require(drawing.lines.first { $0.style == .secondary })
        #expect(glyph != nil, "\(drawing.marks)")
        #expect(words?.style == .failure)
        #expect((glyph?.frame.minX ?? 0) > time.frame.maxX)
        #expect((words?.frame.minX ?? 0) > (glyph?.frame.maxX ?? .greatestFiniteMagnitude))
        #expect(drawing.notEncrypted?.help == sentence)
        #expect(unmarked.notEncrypted == nil)
        #expect(!unmarked.lines.contains { $0.text == "Not encrypted" })
        #expect(!unmarked.marks.contains { if case .symbol(.shieldSlash, _, _, _) = $0.shape { true } else { false } })
    }

    /// The row view carries the tooltip over the mark, and a row reused for an unmarked message carries none.
    @Test func theRowViewCarriesTheTooltipOverTheMark() throws {
        // Arrange
        let view = TranscriptSendingTests.rowView(showing: try Self.row(.sentInClear(.message)), context: Self.context)

        // Act
        let marked = view.notEncryptedToolTip
        view.prepareForReuse()
        view.configure(
            TimelineRowConfiguration(
                item: try Self.row(.notEncrypted), prepared: nil, textHeight: 18, image: nil, context: Self.context, handler: SendingRowHandler()))
        let reused = view.notEncryptedToolTip

        // Assert
        #expect(marked == "This message was sent without encryption.")
        #expect(reused == nil)
    }

    /// The mark is an element of its own for VoiceOver: an image named by its sentence among the row's parts, so a reader
    /// on the shield hears it; a row reused for an unmarked message lists none (D11: the sentence was only the mark's
    /// tooltip and the whole row's help, and no element on the shield carried it).
    /// Mistake: no element for the mark, one without the sentence, or one left behind on a reused row.
    @Test func theMarkIsAnElementNamedByItsSentence() throws {
        // Arrange
        let view = TranscriptSendingTests.rowView(showing: try Self.row(.sentInClear(.message)), context: Self.context)
        let shields = {
            view.accessibilityParts(listedBy: view).compactMap { $0 as? NSView }.filter { $0.accessibilityRole() == .image }
                .map { $0.accessibilityLabel() ?? "" }
        }

        // Act
        let marked = shields()
        view.prepareForReuse()
        view.configure(
            TimelineRowConfiguration(
                item: try Self.row(.notEncrypted), prepared: nil, textHeight: 18, image: nil, context: Self.context, handler: SendingRowHandler()))
        let reused = shields()

        // Assert
        #expect(marked == ["This message was sent without encryption."], "\(marked)")
        #expect(reused.isEmpty, "\(reused)")
    }

    /// VoiceOver hears the mark's words after the message, and nothing for an unmarked one; the sentence is the help.
    @Test func voiceOverSaysTheMessageWasSentWithoutEncryption() throws {
        // Arrange
        let rows = (message: try Self.row(.sentInClear(.message)), edit: try Self.row(.sentInClear(.ignoredEdit)), plain: try Self.row(.notEncrypted))

        // Act
        let marked = TimelineRowDescription(item: rows.message, context: Self.context).label.filter(Self.isShown)
        let edit = TimelineRowDescription(item: rows.edit, context: Self.context).label.filter(Self.isShown)
        let plain = TimelineRowDescription(item: rows.plain, context: Self.context).label.filter(Self.isShown)

        // Assert
        #expect(marked.hasSuffix(", not encrypted"), "\(marked)")
        #expect(edit.hasSuffix(", unencrypted edit ignored"), "\(edit)")
        #expect(plain.hasSuffix("wire it now"), "\(plain)")
    }

    /// The room list's preview of a marked latest message starts "Not encrypted: ", for its text and for media.
    @Test func theRoomListPreviewStartsWithNotEncrypted() {
        // Arrange
        let previews = (text: RoomPreview.notEncrypted(.text(UserText("wire it now"))), media: RoomPreview.notEncrypted(.media))

        // Act
        let text = RoomListText.preview(previews.text).filter(Self.isShown)
        let media = RoomListText.preview(previews.media).filter(Self.isShown)

        // Assert
        #expect(text == "Not encrypted: wire it now")
        #expect(media == "Not encrypted: Attachment")
    }

    /// Whether a character is drawn (not a bidirectional isolate).
    static func isShown(_ character: Character) -> Bool {
        character != "\u{2068}" && character != "\u{2069}"
    }
}
