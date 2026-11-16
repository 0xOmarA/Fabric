import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_fail` (agent access 7, 7.9, 10.1, 10.2) through the production composition serving the fixture catalog and
/// the shipped relay: every common `ToolError` code and the fixture's registered domain failure reach the client as an
/// `isError` result whose text leads with the code, so each wire form runs once end to end (AA-T9's fixture legs). The
/// SDK validates every result against the official schema of the session's revision as it reads it.
@Suite(.scratchDirectory, .serialized)
struct FixtureFailToolTests {
    /// Every code the fixture is asked for leads its `isError` result, and the domain failure's sentence names the
    /// account and the number its template slots take.
    @Test func everyCodeRendersAsAnErrorLeadingWithItsCode() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            var answers: [ToolCallAnswer] = []
            for code in Self.codes {
                answers.append(ToolCallAnswer(try await client.callTool("fixture_fail", arguments: ["case": .string(code)])))
            }
            let domain = try await client.callTool("fixture_fail", arguments: ["case": "fixture_refused"])
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answers == Self.codes.map { ToolCallAnswer(isError: true, leadingCode: $0) })
            #expect(
                try domain.member("content").elements().first?.decode(String.self, at: "text")
                    == "fixture_refused: \(kit.world.alice.user.userID) refused the fixture 3 times.")
        }
    }

    /// Every code the fixture raises, the domain one last.
    private static let codes = [
        "invalid_argument", "account_required", "account_not_found", "account_unavailable", "conversation_not_found", "not_in_conversation",
        "event_not_found", "person_not_found", "person_blocked", "encrypted_conversations_excluded", "no_pending_invite", "operation_not_found",
        "not_supported", "needs_full_account", "facts_unknown", "not_permitted_in_conversation", "scope_insufficient", "client_not_approved",
        "client_denied", "client_unidentifiable", "rate_limited", "busy", "too_many_waits", "cursor_invalid", "cursor_expired",
        "waiting_for_owner", "server_unreachable", "server_refused", "request_id_conflict", "not_cancellable", "confirmation_required",
        "confirmation_declined", "too_large", "file_not_allowed", "file_unreadable", "file_not_prepared", "result_too_large",
        "fabric_restarted", "internal_fault", "other_server_not_allowed", "fixture_refused",
    ]
}

/// What the generic tests need to call `fixture_fail` (agent access 17.4): a case that always fails, and the default
/// oracle (no state-changing request).
extension FixtureFailToolTests: ToolCaseProvider {
    /// The registered domain failure.
    static let toolCase = ToolCase("fixture_fail", arguments: ["case": .literal("fixture_refused")])
}
