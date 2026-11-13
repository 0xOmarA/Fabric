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

    /// A row context of the main timeline, with `remedies`.
    static func context(_ remedies: UndecryptableRemedies) -> TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"), remedies: remedies)
    }

    /// An unverified Mac of an account with key storage: every remedy there is.
    static let everyRemedy = UndecryptableRemedies(thisMac: .unverified, keyStorage: true)

    /// Each reason has its own sentence; only the reason EI cannot establish uses the general one.
    @Test func everyReasonSaysItsOwnSentence() {
        // Arrange
        let reasons = Self.reasons

        // Act
        let sentences = reasons.map { UndecryptableText.sentence(of: $0, remedies: Self.everyRemedy) }

        // Assert
        #expect(Set(sentences).count == sentences.count)
        #expect(sentences.last == "Unable to decrypt this message")
        #expect(UndecryptableText.sentence(of: .sentBeforeThisDevice, remedies: Self.everyRemedy) == "Sent before you signed in on this Mac. Verify this Mac or enter your recovery key to read it.")
        #expect(UndecryptableText.sentence(of: .withheld(.unverified), remedies: Self.everyRemedy) == "The sender's device didn't share this message because this Mac isn't verified.")
        #expect(UndecryptableText.sentence(of: .withheld(.historyNotShared), remedies: Self.everyRemedy) == "Sent before you joined, and this conversation doesn't share earlier messages.")
        #expect(
            UndecryptableText.sentence(of: .askingOtherDevices(.sentBeforeThisDevice), remedies: Self.everyRemedy)
                == "Asking your other devices for this message's key… You can also enter your recovery key in Settings › Privacy & Security.")
    }

    /// With every remedy there is, the rows whose key another verified device or the key backup could bring draw
    /// Encryption Settings… after their words and offer it first to VoiceOver; the others draw their words alone and offer
    /// only Copy Link and View Source.
    @Test func onlyRemediableReasonsOfferEncryptionSettings() throws {
        // Arrange
        let remediable: Set<String> = ["sentBeforeThisDevice", "backupCopyUnusable", "ratchetedPastIndex", "withheld(unverified)", "askingOtherDevices"]
        let context = Self.context(Self.everyRemedy)

        for reason in Self.reasons {
            // Act
            let item = try Self.row(reason)
            let drawing = TimelineRowLines.drawing(for: item, width: 900, height: 80, context: context, reveal: .resting)
            let description = TimelineRowDescription(item: item, context: context)
            let name = Self.name(of: reason)
            let sentence = UndecryptableText.sentence(of: reason, remedies: Self.everyRemedy)

            // Assert
            #expect(drawing.lines.contains { $0.text == sentence }, "\(name)")
            #expect(description.label.contains(sentence), "\(name)")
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

    /// A row names a remedy only where the account has it (the owner's account: history from before this Mac verified):
    /// the recovery key only with key storage to unlock, verifying this Mac only while it is not verified, and the
    /// Encryption Settings… link only beside a remedy named; where neither helps (a verified Mac without key storage, or
    /// nothing known yet) the row says why and names nothing.
    @Test func eachRemedyIsNamedOnlyWhereTheAccountHasIt() throws {
        // Arrange
        let standings: [UndecryptableRemedies.ThisMac] = [.verified, .unverified, .unknown]
        let reasons: [UndecryptableReason] = [
            .sentBeforeThisDevice, .askingOtherDevices(.sentBeforeThisDevice), .ratchetedPastIndex(firstKnown: MessageIndex(4)), .withheld(.unverified),
        ]

        for thisMac in standings {
            for keyStorage in [true, false] {
                let remedies = UndecryptableRemedies(thisMac: thisMac, keyStorage: keyStorage)
                let context = Self.context(remedies)
                for reason in reasons {
                    // Act
                    let item = try Self.row(reason)
                    let sentence = UndecryptableText.sentence(of: reason, remedies: remedies)
                    let drawing = TimelineRowLines.drawing(for: item, width: 900, height: 80, context: context, reveal: .resting)
                    let actions = TimelineRowDescription(item: item, context: context).actions
                    let named = sentence.contains("recovery key") || sentence.contains("Verify this Mac")
                    let subject = "\(Self.name(of: reason)) on a \(thisMac) Mac, key storage \(keyStorage): “\(sentence)”"

                    // Assert
                    #expect(keyStorage || !sentence.contains("recovery key"), "\(subject)")
                    #expect(thisMac == .unverified || !sentence.contains("Verify this Mac"), "\(subject)")
                    if case .withheld = reason {
                        #expect((drawing.inlineAction != nil) == (thisMac != .verified), "\(subject)")
                    } else {
                        #expect((drawing.inlineAction != nil) == named, "\(subject)")
                        #expect(actions.contains(.openEncryptionSettings) == named, "\(subject)")
                    }
                }
            }
        }
        #expect(
            UndecryptableText.sentence(of: .sentBeforeThisDevice, remedies: UndecryptableRemedies(thisMac: .verified, keyStorage: true))
                == "Sent before you signed in on this Mac. Enter your recovery key in Settings › Privacy & Security to read it.")
        #expect(
            UndecryptableText.sentence(of: .sentBeforeThisDevice, remedies: UndecryptableRemedies(thisMac: .unverified, keyStorage: false))
                == "Sent before you signed in on this Mac. Verify this Mac to read it.")
        #expect(UndecryptableText.sentence(of: .sentBeforeThisDevice, remedies: .unknown) == "Sent before you signed in on this Mac.")
    }

    /// A short name of `reason` for the expectations.
    private static func name(of reason: UndecryptableReason) -> String {
        switch reason {
        case .sentBeforeThisDevice: "sentBeforeThisDevice"
        case .backupCopyUnusable: "backupCopyUnusable"
        case .ratchetedPastIndex: "ratchetedPastIndex"
        case .withheld(.unverified): "withheld(unverified)"
        case .askingOtherDevices: "askingOtherDevices"
        default: "\(reason)"
        }
    }
}
