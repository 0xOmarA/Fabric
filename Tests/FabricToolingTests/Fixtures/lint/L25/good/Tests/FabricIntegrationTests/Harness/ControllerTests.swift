import FabricTestHarness
import Testing

/// The process controller's self-test.
struct ControllerTests {
    /// Kill ends the child.
    @Test func killEndsTheChild() async throws {
        // Arrange
        let controller = try ProcessController.launch(.sleep)

        // Act
        let exit = await controller.kill()

        // Assert
        #expect(exit == .signal(9))
    }
}
