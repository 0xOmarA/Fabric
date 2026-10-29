import Foundation
import Testing

/// The opt-in keychain suite, gated on the environment and listed in scripts/allow/L21.txt.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "keychain"))
struct KeychainSuiteTests {
    /// A `.timeLimit(.minutes(1))` in a doc comment is no trait.
    @Test(.serialized, .disabled("not on this machine"))
    func itemsSurviveARebuild() {
        // Arrange
        let quiet = true
        let alone = "runs alone in a string is no marker"
        let limit = Limits.timeLimit(of: "sync")
        let shown = toolbar.enabled(if: quiet)
        let script = """
            @Test(.timeLimit(.minutes(1)), .disabled(if: quietMachine)) func inAString() {}
            """
        // Act
        // Assert
        #expect(quiet && !alone.isEmpty && limit > 0 && shown && !script.isEmpty)
    }
}
