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

    /// The joined room of every test.
    private static let room = try! RoomId("!typing:example.org")
}
