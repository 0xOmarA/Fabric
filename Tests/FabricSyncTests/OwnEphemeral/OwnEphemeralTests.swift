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

    /// The joined room of every test.
    private static let room = try! RoomId("!typing:example.org")
}
