import FabricCore
import FabricE2EE
import FabricProtocol
import Testing

@testable import FabricUI

/// An ended verification shows a mark that tells a completed check from one still waiting for keys and from one that did
/// not verify (C-39).
@MainActor
struct VerificationEndMarkTests {
    /// Verified, verified without its keys yet, and each way of not verifying get three different marks, the first a
    /// green tick and the last a red exclamation mark.
    @Test func eachEndHasItsOwnMark() throws {
        // Arrange
        let verified = VerificationResult.verified(VerifiedSubjects(user: try UserId("@bob:example.org"), device: nil, masterKey: nil))
        let waiting = VerificationResult.verifiedWithoutSecrets(missing: [])
        let notVerified: [VerificationResult] = [.timedOut, .cancelled(by: .peer, code: .user)]

        // Act
        let done = VerificationSheetView.endMark(of: verified)
        let keys = VerificationSheetView.endMark(of: waiting)
        let failed = notVerified.map { VerificationSheetView.endMark(of: $0) }

        // Assert
        #expect(done.symbol == .checkmarkCircleFill && done.ink == .primaryGreen)
        #expect(keys.symbol != done.symbol && keys.ink != done.ink)
        #expect(failed.allSatisfy { $0.symbol == .exclamationmarkCircle && $0.ink == .inputError })
    }
}
