import AppKit
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// A message from a device its sender has not cross-signed (`end_to_end_encryption.md` lines 68 to 71, "SHOULD NOT be
/// displayed"): the timeline collapses it to a line naming the sender with Show Message, its words reach neither the
/// row, VoiceOver, a quote nor the row's actions, and once shown it is a message row again. Messages whose device is
/// trusted, or whose sender publishes no identity, show as they are.
@MainActor
struct UnverifiedDeviceRowTests {
    /// The held message.
    static let held = try! EventId("$held:example.org")
    /// A message from a signed device.
    static let signed = try! EventId("$signed:example.org")

    /// A message row of `event` whose content decrypted with `authenticity`.
    static func row(_ event: EventId, _ authenticity: MessageAuthenticity) throws -> TimelineItem {
        let header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .decrypted(authenticity))
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "the secret plan"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(item))
    }

    /// A row context of the main timeline.
    static var context: TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
    }

    /// Only the message from a device Alice has not cross-signed collapses; trusted, cross-signed-but-unverified and
    /// identityless devices' messages stay messages, and a shown event stays a message.
    @Test func onlyMessagesFromUnsignedDevicesCollapseUntilShown() throws {
        // Arrange
        let rows = [
            try Self.row(Self.held, .notCrossSigned), try Self.row(Self.signed, .verified),
            try Self.row(try EventId("$pinned:example.org"), .crossSignedUnverifiedUser), try Self.row(try EventId("$legacy:example.org"), .identitylessDevice),
        ]

        // Act
        let collapsed = UnverifiedDeviceHold.collapsed(rows, shown: [])
        let shown = UnverifiedDeviceHold.collapsed(rows, shown: [Self.held])

        // Assert
        guard case .fromUnverifiedDevice(let header) = collapsed[0].content else {
            Issue.record("the unsigned device's message is not collapsed: \(collapsed[0].content)")
            return
        }
        #expect(header.event == Self.held)
        #expect(collapsed[0].id == rows[0].id)
        #expect(Array(collapsed.dropFirst()) == Array(rows.dropFirst()))
        #expect(shown == rows)
    }

    /// The collapsed row draws the sentence naming Alice and Show Message after it, never the message's words; VoiceOver
    /// hears its short words in the label and the sentence as the help, and is offered Show Message first, and nothing
    /// that reads, answers or copies the message.
    @Test func theCollapsedRowSaysWhyAndOffersShowMessageAlone() throws {
        // Arrange
        let item = try #require(UnverifiedDeviceHold.collapsed([try Self.row(Self.held, .notCrossSigned)], shown: []).first)

        // Act
        let drawing = TimelineRowLines.drawing(for: item, width: 700, height: 80, context: Self.context, reveal: .resting)
        let description = TimelineRowDescription(item: item, context: Self.context)

        // Assert
        let texts = drawing.lines.map { $0.text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" } }
        #expect(texts.contains("Hidden: sent from a device Alice hasn't verified."))
        #expect(!texts.contains { $0.contains("secret plan") })
        let control = try #require(drawing.inlineAction)
        #expect(control.action == .showMessage)
        #expect(control.title == "Show Message")
        let sentence = try #require(drawing.lines.first { $0.text.contains("Hidden") })
        #expect(control.frame.minX > sentence.frame.maxX)
        #expect(!description.label.contains("secret plan"))
        #expect(description.label.hasSuffix("hidden, unverified device"))
        #expect(description.help?.contains("hasn't verified the device that sent this message") == true)
        #expect(description.actions == [.showMessage, .copyLink])
    }

    /// A quote of a message from an unsigned device names why it is hidden, not its words, whether the original is
    /// collapsed or was read before the timeline collapsed it.
    @Test func aQuoteOfAnUnsignedDevicesMessageNeverShowsItsWords() throws {
        // Arrange
        let original = try Self.row(Self.held, .notCrossSigned)
        let collapsed = try #require(UnverifiedDeviceHold.collapsed([original], shown: []).first)

        // Act
        let fromOriginal = ReplyQuoteText.of(ReplyQuote(event: Self.held, target: .shown(original.content)), context: Self.context)
        let fromCollapsed = ReplyQuoteText.of(ReplyQuote(event: Self.held, target: .shown(collapsed.content)), context: Self.context)

        // Assert
        for words in [fromOriginal, fromCollapsed] {
            #expect(words.line.filter { $0 != "\u{2068}" && $0 != "\u{2069}" } == "Sent from a device Alice hasn't verified")
            #expect(words.style == .state)
        }
    }

    /// VoiceOver hears the name row's shield as a word after the message: every warning authenticity has its word,
    /// trusted ones add nothing.
    @Test func voiceOverSaysTheShieldsWarning() throws {
        // Arrange
        let cases: [(MessageAuthenticity, String?)] = [
            (.verified, nil), (.crossSignedUnverifiedUser, nil),
            (.senderIdentityChanged, "identity changed"),
            (.identitylessDevice, "no verification"),
        ]

        for (authenticity, warning) in cases {
            // Act
            let label = TimelineRowDescription(item: try Self.row(Self.signed, authenticity), context: Self.context).label
                .filter { $0 != "\u{2068}" && $0 != "\u{2069}" }

            // Assert
            #expect(label.contains("the secret plan"))
            if let warning {
                #expect(label.hasSuffix(warning), "\(authenticity)")
            } else {
                #expect(label.hasSuffix("the secret plan"), "\(authenticity)")
            }
        }
    }
}
