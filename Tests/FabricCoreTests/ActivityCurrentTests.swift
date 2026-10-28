import FabricCore
import Testing

/// `Activity.current` (backbone 3.7, CR-W13-40): the activity that counts the calling task, so a component that fans out
/// inside its caller's task counts its children where the caller is counted.
struct ActivityCurrentTests {
    /// Inside a tracked root `current` is that root's activity, the same ledger; outside any tracked task it is
    /// `.untracked`, and inside a root of another activity it is that other one.
    @Test func currentIsTheActivityThatCountsTheCallingTask() async {
        // Arrange
        let first = Activity.tracked()
        let second = Activity.tracked()

        // Act
        let insideFirst = await first.root("test.first") { Activity.current }.value
        let insideSecond = await second.root("test.second") { Activity.current }.value
        let outside = Activity.current

        // Assert
        #expect(Self.sameLedger(insideFirst, first))
        #expect(Self.sameLedger(insideSecond, second))
        #expect(!Self.sameLedger(insideFirst, second))
        #expect(outside.snapshot == nil)
    }

    /// Whether `activity` is tracked by the ledger of `expected`.
    private static func sameLedger(_ activity: Activity, _ expected: Activity) -> Bool {
        switch (activity, expected) {
        case (.tracked(let ledger), .tracked(let other)): ledger === other
        case (.untracked, _), (.tracked, .untracked): false
        }
    }
}
