import FabricAppRole
import FabricStrings
import FabricWork
import Testing

/// An emoji the person chose is recorded to be sent or the person is told it was not, never nothing (owner,
/// 2026-11-13): the window's React hands its record through `ChosenReaction`.
struct ChosenReactionTests {
    /// A record the inbox refuses (the disk is full) tells the person once, in Fabric's words; one it takes tells nothing.
    @Test func aChoiceThatCannotBeRecordedIsToldNeverDropped() async {
        // Arrange
        var told: [String] = []
        var recorded = 0

        // Act
        await ChosenReaction.record { () async throws in
            throw CommandSubmitFailure.diskFull
        } otherwiseTell: { told.append($0) }
        let afterFailure = told
        await ChosenReaction.record { () async throws in
            recorded += 1
        } otherwiseTell: { told.append($0) }

        // Assert
        #expect(afterFailure == [L10n.reactionNotRecorded()])
        #expect(told == afterFailure && recorded == 1)
    }
}
