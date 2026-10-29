@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import Testing

/// The persisted form of a flow's end (EI 1.5 `verification_flow`, the sealed phase and `outcome_detail`): every local
/// cancel cause comes back as written, and an end written before causes existed reads as the user's cancel, the one
/// local cancel that build had words for. Weaker oracle: Fabric's own coding on both sides.
struct VerificationResultCodingTests {
    /// Each cause, and a peer's cancel, round-trips; a stored local cancel without a cause decodes as `.user`; an
    /// unknown cause is refused rather than guessed.
    @Test func everyLocalCancelCauseRoundTripsAndAnOldRowReadsAsUserCancel() throws {
        // Arrange
        let results = LocalCancelCause.allCases.map { VerificationResult.cancelled(by: .local($0), code: .keyMismatch) }
            + [.cancelled(by: .peer, code: .accepted)]
        let old = try JSONDocument.parse(Array(#"{"result":"cancelled","by":"local","code":"m.user"}"#.utf8))
        let unknown = try JSONDocument.parse(Array(#"{"result":"cancelled","by":"local","cause":"shrug","code":"m.user"}"#.utf8))

        // Act
        let decoded = try results.map { try PhaseCoding.decodeResult(try JSONDocument.parse(PhaseCoding.encode($0).encoded()).root) }
        let oldResult = try PhaseCoding.decodeResult(old.root)
        let unknownResult = try? PhaseCoding.decodeResult(unknown.root)

        // Assert
        #expect(decoded == results)
        #expect(LocalCancelCause.allCases.count == 8)
        #expect(oldResult == .cancelled(by: .local(.user), code: .user))
        #expect(unknownResult == nil)
    }
}
