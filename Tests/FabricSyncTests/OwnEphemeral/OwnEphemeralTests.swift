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
    /// Three typing states queued for one room before the owner ran (typing, stopped, typing) send one request: the
    /// latest, `typing: true` with the 10 s server timeout.
    @Test func queuedTypingStatesForOneRoomSendOnlyTheLatest() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        try await harness.submitThenImport([
            SetTypingCommand(room: Self.room, typing: .typing), SetTypingCommand(room: Self.room, typing: .stopped),
            SetTypingCommand(room: Self.room, typing: .typing),
        ])

        // Act
        try await harness.running {
            try await harness.until("the typing intent settles") { try await harness.intents().isEmpty }
        }

        // Assert
        #expect(harness.server.typing == [ServedTyping(room: Self.room, typing: true, timeout: 10_000)])
    }

    /// A start and its stop queued together send only the stop, without a timeout.
    @Test func queuedStartAndStopSendOnlyTheStop() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing), SetTypingCommand(room: Self.room, typing: .stopped)])

        // Act
        try await harness.running {
            try await harness.until("the typing intent settles") { try await harness.intents().isEmpty }
        }

        // Assert
        #expect(harness.server.typing == [ServedTyping(room: Self.room, typing: false, timeout: nil)])
    }

    /// The user stops while the start is at the server: the one live intent sends the stop right after the start's
    /// response, so the room never keeps showing a typer who stopped.
    @Test func stopArrivingWhileTheStartIsInFlightIsSentAfterIt() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        harness.server.holdFirstTyping()
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])

        var liveWhileHeld: [IntentState] = []

        // Act
        try await harness.running {
            try await harness.until("the start is at the server") { harness.server.holding }
            try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .stopped)])
            liveWhileHeld = try await harness.intents()
            harness.server.release()
            try await harness.until("the typing intent settles") { try await harness.intents().isEmpty }
        }

        // Assert
        #expect(liveWhileHeld == [.pending])
        #expect(
            harness.server.typing == [
                ServedTyping(room: Self.room, typing: true, timeout: 10_000), ServedTyping(room: Self.room, typing: false, timeout: nil),
            ])
    }

    /// A typing request the server refuses for good (the user left the room) is dropped: no failed row stays behind
    /// to wait for a Retry nobody is shown, and the next state queues a new intent that is sent.
    @Test func refusedTypingLeavesNoFailedRowAndTheNextStateIsSent() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        harness.server.refuseNextTyping(.forbidden, status: 403)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])

        // Act
        try await harness.running {
            try await harness.until("the refused intent is gone") { try await harness.intents().isEmpty }
            try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .stopped)])
            try await harness.until("the next intent settles") { try await harness.intents().isEmpty && harness.server.typing.count == 2 }
        }

        // Assert
        #expect(harness.server.typing.map(\.typing) == [true, false])
        #expect(try await harness.intents().isEmpty)
    }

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

    /// Two presence choices queued together publish one request with the latest, and the snapshot the sync engine
    /// plans from reads that choice.
    @Test func queuedPresenceChoicesPublishOnlyTheLatest() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let before = try await harness.fixture.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }
        try await harness.submitThenImport([SetPresenceCommand(presence: .unavailable), SetPresenceCommand(presence: .offline)])

        // Act
        try await harness.running {
            try await harness.until("the presence intent settles") { try await harness.intents().isEmpty }
        }
        let chosen = try await harness.fixture.read { snapshot throws(StoreFailure) in try PresenceOutbox.chosen(in: snapshot) }

        // Assert
        #expect(before == .online)
        #expect(harness.server.presence == ["offline"])
        #expect(chosen == .offline)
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
