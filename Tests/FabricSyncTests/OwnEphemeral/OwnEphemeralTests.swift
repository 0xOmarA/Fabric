import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The user's typing states and presence choice from command to request (DC 5.6, 12.1 `sync.typing` and
/// `sync.presence`): each key coalesces to its newest value, the request carries exactly that value, a value that
/// changes while a request is in flight goes out after it, and a request refused for good leaves no failed row.
@Suite(.scratchDirectory)
struct OwnEphemeralTests {
    /// A typing command for a room the store has never seen creates no intent and sends nothing.
    @Test func typingInAnUnknownRoomIsIgnored() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let unknown = try RoomId("!unknown:example.org")

        // Act
        try await harness.submitThenImport([SetTypingCommand(room: unknown, typing: .typing)])

        // Assert
        #expect(try await harness.intents().isEmpty)
    }

    /// A choice with a status message sends it as `status_msg` beside the presence, in one request.
    @Test func presenceChoiceWithAStatusSendsStatusMsg() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let intent = try await harness.submitImportingIntent(SetPresenceCommand(presence: .online, status: .message(try PresenceStatusText("In a meeting"))))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.presenceBodies == [#"{"presence":"online","status_msg":"In a meeting"}"#])
    }

    /// A second choice imported before the first was sent coalesces into one request with the newer state and status.
    @Test func newerStatusBeforeSendingCoalescesToIt() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let intent = try await harness.submitImportingIntent(SetPresenceCommand(presence: .online, status: .message(try PresenceStatusText("Lunch"))))
        _ = try await harness.submitImportingIntent(SetPresenceCommand(presence: .unavailable, status: .message(try PresenceStatusText("In a meeting"))))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.presenceBodies == [#"{"presence":"unavailable","status_msg":"In a meeting"}"#])
    }

    /// Clearing the status message sends `status_msg` empty, so the server clears it; a choice that leaves the message
    /// sends no `status_msg` at all.
    @Test func clearedStatusSendsAnEmptyStatusMsgAndAnUnchangedOneSendsNone() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let unchanged = try await harness.submitImportingIntent(SetPresenceCommand(presence: .online))
        _ = try await harness.run(unchanged)

        // Act
        let cleared = try await harness.submitImportingIntent(SetPresenceCommand(presence: .online, status: .cleared))
        let outcome = try await harness.run(cleared)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.presenceBodies == [#"{"presence":"online"}"#, #"{"presence":"online","status_msg":""}"#])
    }

    /// A later choice that leaves the status message sends the message the user last set again, so changing only the
    /// presence never drops the status on a server that clears an absent `status_msg`.
    @Test func choiceLeavingTheStatusSendsTheLastSetOneAgain() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let first = try await harness.submitImportingIntent(SetPresenceCommand(presence: .online, status: .message(try PresenceStatusText("Lunch"))))
        _ = try await harness.run(first)

        // Act
        let second = try await harness.submitImportingIntent(SetPresenceCommand(presence: .unavailable))
        let outcome = try await harness.run(second)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(
            harness.server.presenceBodies == [
                #"{"presence":"online","status_msg":"Lunch"}"#, #"{"presence":"unavailable","status_msg":"Lunch"}"#,
            ])
    }

    /// A guest's choice that sets a status message is refused whole (the explicit status is not offered to guests),
    /// while a choice without one is still kept for `set_presence`.
    @Test func guestPresenceChoiceWithAStatusIsRefused() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room, publication: .dropped)
        _ = try await harness.submitImportingIntent(SetPresenceCommand(presence: .offline, status: .message(try PresenceStatusText("Away"))))
        let afterStatus = try await harness.fixture.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }

        // Act
        _ = try await harness.submitImportingIntent(SetPresenceCommand(presence: .unavailable))
        let afterPlain = try await harness.fixture.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }
        let intents = try await harness.intents()

        // Assert
        #expect(afterStatus == .online)
        #expect(afterPlain == .unavailable)
        #expect(intents.isEmpty)
    }

    /// A status message longer than the limit, or empty, is not a message (DC 12.1).
    @Test(arguments: [String(repeating: "a", count: PresenceStatusText.maximumCharacters + 1), ""])
    func statusTextOutsideTheLimitIsRefused(_ text: String) {
        // Arrange
        let expected: PresenceStatusTextError = text.isEmpty ? .empty : .tooLong

        // Act
        let result = Result { () throws(PresenceStatusTextError) -> PresenceStatusText in try PresenceStatusText(text) }

        // Assert
        #expect(throws: expected) { try result.get() }
    }

    /// The joined room of every test.
    private static let room = try! RoomId("!typing:example.org")
}
