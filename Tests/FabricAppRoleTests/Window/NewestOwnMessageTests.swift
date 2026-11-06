import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricUI
import Testing

/// Up in an empty composer as a pure rule (ES 1.8.6, `NewestOwnMessage`): the newest own text message the timeline
/// shows that offers Edit, with the mentions it already makes, so an edit from Up pings only the users it adds. The
/// pane handing the rule its shown timeline is `TimelineActionsTests`' `upInAnEmptyComposerOffersTheNewestOwnMessage`.
struct NewestOwnMessageTests {
    /// A joined, unencrypted room whose power levels are not read yet: Edit needs no power level.
    static let plainRoom = RowRoomCapabilities.read(
        RoomCapabilities(user: TimelineRowFixtures.me, powerReading: .unknown(.notYetLoaded), membership: .joined, encryption: .unencrypted))
    /// The same room, encrypted.
    static let encryptedRoom = RowRoomCapabilities.read(
        RoomCapabilities(user: TimelineRowFixtures.me, powerReading: .unknown(.notYetLoaded), membership: .joined, encryption: .encrypted))

    /// Two own messages, the second mentioning Alice, then Alice's later one: the second own message is offered, with
    /// its document and its mention of Alice, not Alice's newer message nor the older own one.
    @Test func theNewestOwnMessageIsOfferedBeforeAnotherMembersLaterOne() throws {
        // Arrange
        let rows = [
            try TimelineRowFixtures.text("$own1:fabric.test", body: "first", own: true, at: 1),
            try TimelineRowFixtures.text("$own2:fabric.test", body: "second", own: true, mentions: [TimelineRowFixtures.alice], at: 2),
            try TimelineRowFixtures.text("$alice:fabric.test", body: "later", own: false, at: 3),
        ]

        // Act
        let lookup = NewestOwnMessage.lookup(in: rows, capabilities: .member, room: Self.plainRoom, thread: .main)

        // Assert
        #expect(
            lookup
                == .message(
                    EditableMessage(
                        event: try EventId("$own2:fabric.test"), document: RichContent.document(plainBody: "second"),
                        mentions: DocumentMentions(users: [TimelineRowFixtures.alice], room: .absent))))
    }

    /// Rows that are the account's but no shown text message (a redacted own message, an own message still being sent)
    /// and other members' messages offer nothing to edit.
    @Test func ownRowsThatAreNoShownTextMessageOfferNothingToEdit() throws {
        // Arrange
        let rows = [
            try TimelineRowFixtures.text("$alice:fabric.test", body: "hello", own: false),
            try TimelineRowFixtures.redacted("$gone:fabric.test", own: true),
            try TimelineRowFixtures.outgoing("echo1", kind: .message, body: "on its way"),
        ]

        // Act
        let lookup = NewestOwnMessage.lookup(in: rows, capabilities: .member, room: Self.plainRoom, thread: .main)

        // Assert
        #expect(lookup == EditableMessageLookup.none)
    }

    /// A guest on a server advertising only v1.1 may not send into an encrypted room (`guest_access.md`), so its own
    /// messages there offer no Edit and Up loads nothing; in an unencrypted room the same rows offer the newest one.
    @Test func ownMessagesWhoseEditTheRulesWithholdAreSkipped() throws {
        // Arrange
        let rows = [
            try TimelineRowFixtures.text("$own1:fabric.test", body: "first", own: true, at: 1),
            try TimelineRowFixtures.text("$own2:fabric.test", body: "second", own: true, at: 2),
        ]
        let guest = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1"])))

        // Act
        let encrypted = NewestOwnMessage.lookup(in: rows, capabilities: guest, room: Self.encryptedRoom, thread: .main)
        let unencrypted = NewestOwnMessage.lookup(in: rows, capabilities: guest, room: Self.plainRoom, thread: .main)

        // Assert
        #expect(encrypted == EditableMessageLookup.none)
        guard case .message(let message) = unencrypted else {
            Issue.record("the unencrypted room offered no own message: \(unencrypted)")
            return
        }
        #expect(message.event == (try EventId("$own2:fabric.test")))
    }
}
