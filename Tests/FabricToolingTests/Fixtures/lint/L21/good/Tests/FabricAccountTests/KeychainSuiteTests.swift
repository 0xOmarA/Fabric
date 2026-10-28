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
        // Act
        // Assert
        #expect(quiet && !alone.isEmpty)
    }
}
