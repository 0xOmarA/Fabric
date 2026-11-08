import FabricTestHarness
import Testing

/// A test that starts a tuwunel of its own.
struct RoomTests {
    /// Creates a room.
    @Test func createsARoom() async throws {
        // Arrange
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "rooms"))

        // Act
        let room = try await instance.createRoom()

        // Assert
        #expect(!room.isEmpty)
    }
}
