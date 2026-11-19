import AppKit
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricTextLayout
import FabricUI
import Testing

@testable import FabricPresentation

/// An unverified message keeps its text, with the trust mark beside its timestamp.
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

    /// Unsigned and unverified devices draw the complete body and a shield without an inline action.
    @Test(arguments: [
        (MessageAuthenticity.notCrossSigned, "unverified device"),
        (.crossSignedUnverifiedUser, "unverified identity"),
        (.identitylessDevice, "no verification"),
    ])
    func unverifiedMessageDrawsTheBodyAndShield(authenticity: MessageAuthenticity, word: String) throws {
        // Arrange
        let message = try Self.row(Self.held, authenticity)
        // Act
        let item = try #require(UnverifiedDeviceHold.collapsed([message], shown: []).first)
        let drawing = TimelineRowLines.drawing(for: item, width: 700, height: 80, context: Self.context, reveal: .resting)
        let description = TimelineRowDescription(item: item, context: Self.context)

        // Assert
        #expect(item == message)
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard)
        let text = layout.textRow(for: item, width: try LayoutWidth(points: 600))
        #expect(text?.document == RichContent.document(plainBody: "the secret plan"))
        #expect(drawing.marks.contains { mark in
            if case .symbol(.exclamationmarkShield, _, _, _) = mark.shape { true } else { false }
        })
        #expect(drawing.inlineAction == nil)
        #expect(description.label.contains("the secret plan"))
        #expect(description.label.hasSuffix(word))
        #expect(description.help != nil)
        #expect(!description.actions.contains(.showMessage))
    }

    /// VoiceOver reads the shield's short wording after the message when there is a warning.
    @Test func voiceOverSaysTheShieldsWarning() throws {
        // Arrange
        let cases: [(MessageAuthenticity, String?)] = [
            (.verified, nil), (.crossSignedUnverifiedUser, "unverified identity"),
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

    /// A reply to an unsigned device quotes the displayed message just like any readable original.
    @Test func aQuoteOfAnUnsignedDevicesMessageReadsItsBody() throws {
        // Arrange
        let original = try Self.row(Self.held, .notCrossSigned)
        let item = UnverifiedDeviceHold.collapsed(original, shown: [])

        // Act
        let quote = ReplyQuote(event: Self.held, target: .shown(item.content))
        let words = ReplyQuoteText.of(quote, context: Self.context)

        // Assert
        #expect(words.line == "the secret plan")
        #expect(words.style == .plain)
    }
}
