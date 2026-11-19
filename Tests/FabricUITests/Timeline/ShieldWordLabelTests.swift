import AppKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricRichText
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// The shield in a message row's VoiceOver label is one short word or phrase, and its full sentence is the row's help
/// (DESIGN 3.8.3's table, the lead's decision of 2026-11-17): a run of fifty messages from a sender who does not use
/// verification no longer reads a 4.7 s sentence fifty times. Every case is read from the real row view, as VoiceOver
/// asks it; a row without a shield keeps its label and has no help.
@MainActor
struct ShieldWordLabelTests {
    /// The message.
    static let event = try! EventId("$shield:example.org")
    /// A device of Bob's since signed out.
    nonisolated static let goneDevice = SenderEvidence.device(
        try! DeviceId("GONE"), curve25519: try! Curve25519PublicKey(validating: [9] + Array(repeating: 0, count: 31)),
        ed25519: try! Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)))

    /// A first-of-run message row from Bob saying "wire it now" with `authenticity`.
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

    /// The label and help of the real row view showing `item`, the isolation marks around names taken out.
    static func spoken(_ item: TimelineItem) -> (label: String?, help: String?) {
        let view = TranscriptSendingTests.rowView(showing: item, context: NotEncryptedRowTests.context)
        let cell = TimelineRowCell()
        view.addSubview(cell)
        return withExtendedLifetime(view) {
            (cell.element.accessibilityLabel()?.filter(NotEncryptedRowTests.isShown),
                cell.element.accessibilityHelp()?.filter(NotEncryptedRowTests.isShown))
        }
    }

    /// Each shield's word ends the label, after the message's text, and the shield's sentence is the help; the sentence
    /// is never in the label.
    @Test(arguments: [
        (AuthenticityMark.decrypted(.notCrossSigned), "unverified device",
            "Bob hasn't verified the device that sent this message, so Fabric can't be sure Bob sent it."),
        (.decrypted(.crossSignedUnverifiedUser), "unverified identity", "You haven't verified Bob's identity."),
        (.decrypted(.identitylessDevice), "no verification", "Bob doesn't use verification, so Fabric can't confirm this message came from them."),
        (.decrypted(.unauthenticatedSource(.backup(try! BackupVersion("1")))), "unconfirmed key",
            "The key to this message came from a backup or another device, so Fabric can't confirm who sent it."),
        (.decrypted(.deletedDevice(Self.goneDevice)), "signed-out device", "The device that sent this message has been signed out, so Fabric can't check it anymore."),
        (.sentInClear(.message), "not encrypted", "This message was sent without encryption."),
        (.sentInClear(.ignoredEdit), "unencrypted edit ignored", "This edit was sent without encryption and was ignored."),
    ])
    func theLabelSaysTheShieldsWordAndTheHelpItsSentence(_ authenticity: AuthenticityMark, word: String, sentence: String) throws {
        // Arrange
        let item = try Self.row(authenticity)

        // Act
        let spoken = Self.spoken(item)

        // Assert
        #expect(spoken.label == "Bob, 09:00, wire it now, " + word)
        #expect(spoken.help == sentence)
    }

    /// A message without a shield keeps its label as it was, and its row has no help.
    @Test(arguments: [AuthenticityMark.decrypted(.verified), .notEncrypted])
    func aMessageWithoutAShieldKeepsItsLabelAndHasNoHelp(_ authenticity: AuthenticityMark) throws {
        // Arrange
        let item = try Self.row(authenticity)

        // Act
        let spoken = Self.spoken(item)

        // Assert
        #expect(spoken.label == "Bob, 09:00, wire it now")
        #expect(spoken.help == nil)
    }

    /// A refused sender's row reads the reason and its explanation without the message body.
    @Test(arguments: [
        (UndecryptableReason.invalid(.senderMismatch), "Sender could not be confirmed",
            "The device that encrypted this message does not match its claimed sender."),
        (.invalid(.senderIdentityChanged), "Verified identity changed",
            "You verified this person's identity before it changed. Verify them again to read their messages."),
    ])
    func aRefusedSenderReadsTheReason(_ reason: UndecryptableReason, short: String, sentence: String) throws {
        // Arrange
        let item = try Self.row(.notEncrypted)
        let header = try #require(TimelineRowHeader.header(of: item.content))
        let refused = TimelineItem(id: item.id, content: .undecryptable(header, reason))

        // Act
        let spoken = Self.spoken(refused)

        // Assert
        #expect(spoken.label == "Bob, 09:00, " + short)
        #expect(spoken.help == sentence)
    }
}
