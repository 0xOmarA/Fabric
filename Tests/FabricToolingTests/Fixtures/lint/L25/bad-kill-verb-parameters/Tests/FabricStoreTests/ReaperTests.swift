import Testing

/// New tests that kill through kill verbs with parameters.
struct ReaperTests {
    /// The child dies.
    @Test func childDies() throws {
        // Arrange
        let child = try Child.start()
        let reaper = try Reaper.launch()

        // Act
        kill(child.pid)
        reaper.kill(signal: .kill)

        // Assert
        #expect(child.wait() == .killed)
    }
}
