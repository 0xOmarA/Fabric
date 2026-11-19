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
    @Test(arguments: [MessageAuthenticity.notCrossSigned, .crossSignedUnverifiedUser, .identitylessDevice])
    func unverifiedMessageDrawsTheBodyAndShield(authenticity: MessageAuthenticity) throws {
        // Arrange
        let message = try Self.row(Self.held, authenticity)
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard)

        // Act
        let item = try #require(UnverifiedDeviceHold.collapsed([message], shown: []).first)
        let drawing = TimelineRowLines.drawing(for: item, width: 700, height: 80, context: Self.context, reveal: .resting)
        let description = TimelineRowDescription(item: item, context: Self.context)
        let text = layout.textRow(for: item, width: try LayoutWidth(points: 600))

        // Assert
        #expect(item == message)
        #expect(text?.document == RichContent.document(plainBody: "the secret plan"))
        #expect(drawing.marks.contains { mark in
            if case .symbol(.exclamationmarkShield, _, _, _) = mark.shape { true } else { false }
        })
        #expect(drawing.inlineAction == nil)
        #expect(description.label.contains("the secret plan"))
        #expect(!description.actions.contains(.showMessage))
    }

    /// VoiceOver hears the name row's shield as words after the message: every warning authenticity has its sentence,
    /// trusted ones add nothing.
    @Test func voiceOverSaysTheShieldsWarning() throws {
        // Arrange
        let cases: [(MessageAuthenticity, String?)] = [
            (.verified, nil), (.crossSignedUnverifiedUser, "You haven't verified Alice's identity."),
            (.senderIdentityChanged, "Alice's identity has changed since this message was sent."),
            (.identitylessDevice, "Alice doesn't use verification, so Fabric can't confirm this message came from them."),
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
