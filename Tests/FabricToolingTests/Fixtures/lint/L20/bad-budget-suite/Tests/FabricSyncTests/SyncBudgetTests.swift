import Testing

/// A suite named for a budget, which L20 refuses.
struct SyncBudgetTests {
    @Test func catchUpIsFast() {
        // Arrange
        // Act
        // Assert
        #expect(true)
    }
}

/// A long suite, which L20 refuses as well.
@Suite struct ArchiveLongTests {}
