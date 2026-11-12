import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// AA-G18's oracle on its seeded fault (agent access 4.8, 17.5): with the agent host's `--seeded-fault leaked-token`,
/// `fixture_numbers`' page cursor is plain text bound to no client, and the oracle `TokensGeneric` runs for every case
/// finds exactly that for the fixture's own case, so `tokensAreBoundToTheirClient` is shown to catch a token another
/// client can use.
@Suite(.scratchDirectory, .genericCaseSlot)
struct TokensGenericFaultTests {
    /// Another approved client reads the next page with the first client's cursor; a changed cursor is still refused.
    @Test func leakedTokenIsFound() async throws {
        // Arrange
        let toolCase = FixtureNumbersToolTests.toolCase

        // Act
        let findings = try await TokensGeneric.tokenFindings(
            of: toolCase, era: .modern, catalog: .withFixturesSeeding(.leakedToken), test: #function, file: #fileID)

        // Assert
        #expect(findings == [.otherClientUsed("/structured/next_cursor", "data")])
    }

    /// A confirmation token that does not open asks again, which refuses it; a cursor that gets that answer, or any
    /// token that gets data, is not refused.
    @Test func askingAgainRefusesOnlyAConfirmationToken() throws {
        // Arrange
        let confirmation = IssuedToken(path: "/meta/app.fabric~1error/confirmation", text: "s1.x", passedAs: "confirmation")
        let cursor = IssuedToken(path: "/structured/next_cursor", text: "c1.x", passedAs: "cursor")
        let asksAgain = try Self.answer(code: "confirmation_required")
        let invalid = try Self.answer(code: "cursor_invalid")
        let data = try Self.answer(code: nil)

        // Act
        let refusals = [
            asksAgain.refuses(confirmation), asksAgain.refuses(cursor), invalid.refuses(confirmation), invalid.refuses(cursor),
            data.refuses(confirmation), data.refuses(cursor),
        ]

        // Assert
        #expect(refusals == [true, false, true, true, false, false])
    }

    /// A `call_tool` result with this error code, or none.
    private static func answer(code: String?) throws -> TokenAnswer {
        let text =
            code.map { #"{"is_error":true,"meta":{"app.fabric/error":{"code":"\#($0)"}}}"# } ?? #"{"is_error":false,"structured":{}}"#
        return TokenAnswer(try JSONDocument.parse(Data(text.utf8)).root)
    }
}
