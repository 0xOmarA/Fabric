@testable import FabricE2EE
import Testing

/// What `resetBackup`'s upload wait (EI 1.27, journal step 8) does with each answer of the upload drain: wait while
/// sessions upload, go on once none waits, end with nothing undone once the new version is no longer current, and
/// delete the new version first while it is still current and nothing uploads to it, so the old version is current
/// again.
struct UploadWaitDecisionTests {
    /// Every answer of the drain and the decision it gives.
    @Test(arguments: [
        UploadWaitCase(.waiting(sessions: 2), .wait),
        UploadWaitCase(.drained, .storeTheKey),
        UploadWaitCase(.versionNotCurrent, .end(.backupVersionChanged)),
        UploadWaitCase(.paused(.noVersion), .end(.backupVersionChanged)),
        UploadWaitCase(.paused(.versionToReadAgain), .end(.backupVersionChanged)),
        UploadWaitCase(.paused(.disabledByPreference), .deleteTheNewVersion(then: .backupDisabled)),
        UploadWaitCase(.paused(.notTrusted), .deleteTheNewVersion(then: .backupVersionChanged)),
    ])
    func answerDecides(_ example: UploadWaitCase) {
        // Arrange
        let drain = example.drain

        // Act
        let decision = UploadWaitDecision(drain)

        // Assert
        #expect(decision == example.decision)
    }
}

/// One answer of the upload drain and the decision the wait must make on it.
struct UploadWaitCase: Sendable, CustomTestStringConvertible {
    /// The drain's answer.
    let drain: UploadDrain
    /// The decision.
    let decision: UploadWaitDecision

    /// A case from its parts.
    init(_ drain: UploadDrain, _ decision: UploadWaitDecision) {
        self.drain = drain
        self.decision = decision
    }

    /// The answer, as the test's name.
    var testDescription: String {
        String(describing: drain)
    }
}
