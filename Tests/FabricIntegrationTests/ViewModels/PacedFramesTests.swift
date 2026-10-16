import FabricTestHarness
import Testing

/// The catch-up scenario's frame driver ends at its deadline and at its task's cancellation (the integration suite's
/// `hostile` sweep cell hung for days when a time limit cancelled the catch-up test and the driver went on looping on
/// the main actor, holding every main-actor test and the server slots they held).
@Suite(.timeLimit(.minutes(1)))
struct PacedFramesTests {
    /// The task driving frames for a condition that never holds is cancelled: the drive ends with a timeout that names
    /// the cancellation, long before its own deadline.
    @MainActor @Test func cancelledDriveEndsAtOnce() async {
        // Arrange
        let frames = PacedFrames()
        let task = Task { @MainActor in try await frames.drive("a condition that never holds", timeout: .seconds(5)) { false } }

        // Act
        task.cancel()
        let result = await task.result

        // Assert
        #expect(Self.failure(of: result) == .timedOut(what: "a condition that never holds (cancelled)"))
    }

    /// A drive for a condition that never holds ends at its deadline with a timeout naming the condition.
    @MainActor @Test func driveEndsAtItsDeadline() async {
        // Arrange
        let frames = PacedFrames()

        // Act
        let result = await Task { @MainActor in try await frames.drive("a condition that never holds", timeout: .milliseconds(50)) { false } }.result

        // Assert
        #expect(Self.failure(of: result) == .timedOut(what: "a condition that never holds"))
    }

    /// The harness failure a drive ended with, if any.
    private static func failure(of result: Result<Void, any Error>) -> HarnessFailure? {
        guard case .failure(let error) = result else {
            return nil
        }
        return error as? HarnessFailure
    }
}
