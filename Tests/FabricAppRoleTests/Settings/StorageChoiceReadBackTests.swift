import Testing

@testable import FabricAppRole
@testable import FabricUI

/// Storage's "Keep all encrypted history on this Mac" choice (third audit ST2): a choice that could not be recorded gives
/// way to the stored facts and says so; a recorded one shows the facts the store reads back, not only the click.
@MainActor
struct StorageChoiceReadBackTests {
    /// The facts before the choice.
    static let before = StorageRetentionFacts(usedBytes: 10, encryptedBytes: 4, keepsAll: false, budgetBytes: 100)

    /// A submit that fails: the checkbox shows the stored facts again, with the failure said.
    @Test func aChoiceThatCannotBeRecordedSaysSoAndShowsTheStoredFacts() async {
        // Arrange
        let readBack: @Sendable () async -> StorageRetentionFacts? = { nil }

        // Act
        let figure = await StorageChoiceReadBack.record(true, previous: Self.before, submit: { throw ChoiceFailure.full }, readBack: readBack)

        // Assert
        #expect(figure == StorageFigure(reading: .measured(Self.before), keepFailed: true))
    }

    /// A submit that works: the figure is the store's read-back, its size measured after the import.
    @Test func aRecordedChoiceShowsWhatTheStoreReadsBack() async {
        // Arrange
        let stored = StorageRetentionFacts(usedBytes: 12, encryptedBytes: 4, keepsAll: true, budgetBytes: 100)

        // Act
        let figure = await StorageChoiceReadBack.record(true, previous: Self.before, submit: {}, readBack: { stored })

        // Assert
        #expect(figure == StorageFigure(reading: .measured(stored), keepFailed: false))
    }
}

/// A recording that failed.
private enum ChoiceFailure: Error {
    /// The disk is full.
    case full
}
