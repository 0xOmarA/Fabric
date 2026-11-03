import FabricAgentAccess
import FabricJSON
import FabricMCP
import FabricTestScratchTesting
import Testing

/// AA-T9's legs for the confirmation and file cases (agent access 10.1, 10.2): each renders a text that starts with its
/// code and an error object with its typed members, names a rule or reason but never a path, and maps to 10.1's read
/// code.
@Suite(.scratchDirectory)
struct FileAndConfirmationErrorTests {
    /// The token fallback's answer carries Fabric's prompt and the token in the error object and is retryable; a
    /// declined confirmation is not.
    @Test func confirmationRequiredCarriesThePromptAndTheToken() {
        // Arrange
        let required = ToolError.confirmationRequired(.issued(ConfirmationPrompt(key: "go", text: "Send it?"), token: SealedToken(text: "s1.abc")))
        let declined = ToolError.confirmationDeclined

        // Act
        let objects = [required.errorObject, declined.errorObject]

        // Assert
        #expect(
            objects == [
                ["code": "confirmation_required", "retryable": true, "prompt": "Send it?", "confirmation": "s1.abc"],
                ["code": "confirmation_declined", "retryable": false],
            ])
        #expect(required.message.hasPrefix("confirmation_required: "))
        #expect(declined.message == "confirmation_declined: The confirmation was declined, so nothing was done.")
    }

    /// The file cases name the limit, the rule or the reason as typed members, and the sentence never holds a path.
    @Test func fileCasesNameTheirRuleOrReasonAndNoPath() {
        // Arrange
        let errors: [ToolError] = [.tooLarge(bytes: 104_857_600), .fileNotAllowed(.hidden), .fileUnreadable(.notPermitted), .fileNotPrepared(.locationNotRemovable)]

        // Act
        let objects = errors.map(\.errorObject)

        // Assert
        #expect(
            objects == [
                ["code": "too_large", "retryable": false, "limit_bytes": 104_857_600],
                ["code": "file_not_allowed", "retryable": false, "rule": "hidden"],
                ["code": "file_unreadable", "retryable": false, "reason": "notPermitted"],
                ["code": "file_not_prepared", "retryable": false, "reason": "locationNotRemovable"],
            ])
        #expect(errors.allSatisfy { $0.message.hasPrefix($0.code + ": ") && !$0.message.contains("/") })
    }

    /// A file that changed after the Allow, or a client gone mid-transfer, may succeed on a retry; the other reasons
    /// may not.
    @Test func onlyAChangedFileOrAGoneClientIsRetryable() {
        // Arrange
        let reasons = FileReadRefusal.allCases

        // Act
        let retryable = reasons.filter { ToolError.fileUnreadable($0).retryable }

        // Assert
        #expect(retryable == [.changed, .clientGone])
    }

    /// In a resource read, `too_large` is 10.1's too-large code and the other new cases are refusals, in every era.
    @Test func newCasesTakeTheResourceTablesCodes() {
        // Arrange
        let eras: [MCPEra] = [.modern, .legacy(.legacy)]

        // Act
        let codes = eras.map { era in
            [ToolError.tooLarge(bytes: 1), .fileNotAllowed(.library), .fileUnreadable(.notFound), .confirmationDeclined].map { $0.readCode(era: era) }
        }

        // Assert
        #expect(codes == [[.tooLarge, .refused, .refused, .refused], [.tooLarge, .refused, .refused, .refused]])
    }
}
