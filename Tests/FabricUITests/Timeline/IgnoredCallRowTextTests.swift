import FabricCore
import FabricRichText
import FabricStrings
import FabricSync
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The words of a call invite whose ring was suppressed here (spec `voip_events.md` "Invitees"; CR-W7-21) and of a
/// room-list preview withheld for an unverified device (owner decision 16, answer 5; CR-W7-22): plain lines until
/// W14.5 and W14.4 draw them, each saying why.
@MainActor
struct IgnoredCallRowTextTests {
    /// The context of a live window in English.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))

    /// A suppressed voice call reads as silenced, a suppressed video call too, and a call for another member names
    /// them; a call that rang still reads as started.
    @Test func ignoredCallLineSaysWhy() throws {
        // Arrange
        let bob = try UserId("@bob:example.org")
        let silenced = try Self.call(.ignored(.voice, .publicConversation))
        let silencedVideo = try Self.call(.ignored(.video, .notificationSettings))
        let forBob = try Self.call(.ignored(.voice, .forAnotherMember(bob)))
        let rang = try Self.call(.invited(.voice))

        // Act
        let lines = [silenced, silencedVideo, forBob, rang].map { TimelineText.summary(of: $0, context: Self.context) }

        // Assert
        #expect(lines[0] == L10n.timelineCallSilenced(sender: UserText("Alice")))
        #expect(lines[1] == L10n.timelineVideoCallSilenced(sender: UserText("Alice")))
        #expect(lines[2] == L10n.timelineCallForOther(sender: UserText("Alice"), invitee: UserText(bob.rawValue)))
        #expect(lines[3] == L10n.timelineCallStarted(sender: UserText("Alice")))
        #expect(lines[0].contains("Silenced"))
        #expect(lines[2].contains(bob.rawValue))
    }

    /// A room whose latest message is from an unverified device previews the sentence, not the message.
    @Test func unverifiedDevicePreviewReadsTheSentence() {
        // Arrange
        let preview = RoomPreview.fromUnverifiedDevice(UserText("Alice"))

        // Act
        let line = RoomListText.preview(preview)

        // Assert
        #expect(line == L10n.roomPreviewFromUnverifiedDevice(sender: UserText("Alice")))
        #expect(line.contains("sent a message from an unverified device"))
    }

    /// A call row from Alice with `event`.
    static func call(_ event: CallEventKind) throws -> TimelineItemContent {
        let id = try EventId("$call:example.org")
        let header = EventHeader(
            event: id, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return .call(CallItem(header: header, call: try CallID("call-1"), event: event))
    }
}
