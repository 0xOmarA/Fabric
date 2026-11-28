import FabricCore
import FabricJSON
@testable import FabricWork
import Testing

/// A queued refusal keeps the account limit the server refused for (C-303 part four): the stored end is
/// `["rejected", code, words or null, {"can_upgrade": …, "info_uri": …}]`, which this build reads back as the refusal,
/// its words and its limit, so a form can say "This limit can be raised." after the work ended. Fails if the limit, the
/// words beside it or the refusal itself is lost in the round trip.
struct RefusalLimitStorageTests {
    /// The limit comes back with the words, and alone when the server said none; the refusal still decodes.
    @Test func aRefusalKeepsItsLimitBesideItsWords() throws {
        // Arrange
        let code = try ErrorCode("M_USER_LIMIT_EXCEEDED")
        let raisable = RefusalLimit(raisable: true, info: "https://example.org/plans")
        let hard = RefusalLimit(raisable: false, info: nil)

        // Act
        let both = StoredReasonText.text(TerminalReason.rejected(code).jsonValue(saying: UserText("Too many rooms"), limit: raisable))
        let limitOnly = StoredReasonText.text(TerminalReason.rejected(code).jsonValue(saying: nil, limit: hard))
        let wordsOnly = StoredReasonText.text(TerminalReason.rejected(code).jsonValue(saying: UserText("Too many rooms")))
        let decoded = try TerminalReason(json: JSONDocument.parse(Array(both.utf8)).root)

        // Assert
        #expect(TerminalReason.refusalLimit(stored: both) == raisable)
        #expect(TerminalReason.serverWords(stored: both) == UserText("Too many rooms"))
        #expect(TerminalReason.refusalLimit(stored: limitOnly) == hard)
        #expect(TerminalReason.serverWords(stored: limitOnly) == nil)
        #expect(TerminalReason.refusalLimit(stored: wordsOnly) == nil)
        #expect(TerminalReason.serverWords(stored: wordsOnly) == UserText("Too many rooms"))
        #expect(decoded == .rejected(code))
    }
}
