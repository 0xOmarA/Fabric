import Testing

/// Shares its type and test name with a suite of RecorderAlphaTests.
@Suite struct SharedNameTests {
    /// Passes.
    @Test func same() {
        #expect(2 * 2 == 4)
    }
}
