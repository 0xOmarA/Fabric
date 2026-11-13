import AppKit
import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRichText
import FabricCrypto
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// A message this Mac cannot decrypt says why in its own words for each reason EI gives, and offers Encryption
/// Settings… exactly where verifying this Mac or entering the recovery key could bring its key.
@MainActor
struct UndecryptableRowTests {
    /// Every reason a row can carry.
    static let reasons: [UndecryptableReason] = [
        .keyNotYetReceived, .sentBeforeThisDevice, .sentBeforeJoin, .withheld(.unverified), .withheld(.blacklisted), .withheld(.unauthorised),
        .withheld(.unavailable), .withheld(.noOlm), .withheld(.historyNotShared), .withheld(.unknown("org.example.other")), .awaitingBackup,
        .backupCopyUnusable(.decryptionFailed), .ratchetedPastIndex(firstKnown: MessageIndex(4)), .olmChannelBroken, .duplicateIndex, .invalid(.badMac),
        .unsupportedAlgorithm(.unknown("org.example.algorithm")), .askingOtherDevices(.sentBeforeThisDevice), .unknown,
    ]

    /// The row of an undecryptable event for `reason`.
    static func row(_ reason: UndecryptableReason) throws -> TimelineItem {
        let event = try EventId("$utd:example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return TimelineItem(id: .item(.event(event)), content: .undecryptable(header, reason))
    }

    /// A row context of the main timeline.
    static var context: TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
    }

    /// Each reason has its own sentence; only the reason EI cannot establish uses the general one.
    @Test func everyReasonSaysItsOwnSentence() {
        // Arrange
        let reasons = Self.reasons

        // Act
        let sentences = reasons.map(UndecryptableText.sentence(of:))

        // Assert
        #expect(Set(sentences).count == sentences.count)
        #expect(sentences.last == "Unable to decrypt this message")
        #expect(UndecryptableText.sentence(of: .sentBeforeThisDevice) == "Sent before you signed in on this Mac. Verify this Mac or enter your recovery key to read it.")
        #expect(UndecryptableText.sentence(of: .withheld(.unverified)) == "The sender's device didn't share this message because this Mac isn't verified.")
        #expect(UndecryptableText.sentence(of: .withheld(.historyNotShared)) == "Sent before you joined, and this conversation doesn't share earlier messages.")
        #expect(UndecryptableText.sentence(of: .askingOtherDevices(.sentBeforeThisDevice)) == "Asking your other devices for this message's key…")
    }

    /// The rows whose key another verified device or the key backup could bring draw Encryption Settings… after their
    /// words and offer it first to VoiceOver; the others draw their words alone and offer only Copy Link and View Source.
    @Test func onlyRemediableReasonsOfferEncryptionSettings() throws {
        // Arrange
        let remediable: Set<String> = ["sentBeforeThisDevice", "backupCopyUnusable", "ratchetedPastIndex", "withheld(unverified)"]

        for reason in Self.reasons {
            // Act
            let item = try Self.row(reason)
            let drawing = TimelineRowLines.drawing(for: item, width: 900, height: 80, context: Self.context, reveal: .resting)
            let description = TimelineRowDescription(item: item, context: Self.context)
            let name = Self.name(of: reason)

            // Assert
            #expect(drawing.lines.contains { $0.text == UndecryptableText.sentence(of: reason) }, "\(name)")
            #expect(description.label.contains(UndecryptableText.sentence(of: reason)), "\(name)")
            if remediable.contains(name) {
                #expect(drawing.inlineAction?.action == .openEncryptionSettings, "\(name)")
                #expect(drawing.inlineAction?.title == "Encryption Settings…", "\(name)")
                #expect(description.actions == [.openEncryptionSettings, .copyLink, .viewSource], "\(name)")
            } else {
                #expect(drawing.inlineAction == nil, "\(name)")
                #expect(description.actions == [.copyLink, .viewSource], "\(name)")
            }
        }
    }

    /// A short name of `reason` for the expectations.
    private static func name(of reason: UndecryptableReason) -> String {
        switch reason {
        case .sentBeforeThisDevice: "sentBeforeThisDevice"
        case .backupCopyUnusable: "backupCopyUnusable"
        case .ratchetedPastIndex: "ratchetedPastIndex"
        case .withheld(.unverified): "withheld(unverified)"
        default: "\(reason)"
        }
    }
}
