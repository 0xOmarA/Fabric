import FabricCore
import Testing

/// Arms a point for the whole process.
struct ArmTests {
    /// The point fails.
    @Test func pointFails() {
        // Arrange
        CrashPoints.arm(CrashPointRule(name: "sync.afterSegment", index: .any, action: .fail))

        // Act
        let outcome = CrashPoint("sync.afterSegment").reach()

        // Assert
        #expect(outcome == .fail)
    }

    /// Arms every rule by reference.
    @Test func everyRuleIsArmed() {
        // Arrange
        let rules = [CrashPointRule(name: "sync.afterParse", index: .any, action: .fail)]

        // Act
        rules.forEach(CrashPoints.arm)

        // Assert
        #expect(CrashPoint("sync.afterParse").reach() == .fail)
    }
}
