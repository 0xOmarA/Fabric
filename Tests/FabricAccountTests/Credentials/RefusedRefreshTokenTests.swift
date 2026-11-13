import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A refresh the server refuses with 401 or 403 is final for that refresh token (EI 1.10): sending it again cannot
/// succeed, so the refresher never does; the access token is used while it still works, and its first rejection ends
/// the session softly, keeping the store. tuwunel refuses with 401 and `soft_logout`; Synapse with 403 `M_FORBIDDEN`
/// and no `soft_logout`, after which `whoami` still accepts the access token.
@Suite(.scratchDirectory)
struct RefusedRefreshTokenTests {
    /// The proactive refresh at half-life is refused. Afterwards nothing sends the refresh token again: not the timer's
    /// next due check, not the replay a new lease's start makes, not the rejection of the access token, which ends the
    /// session softly instead. One refresh request in all, and the account is active until that rejection.
    @Test(arguments: RefusalAnswer.allCases)
    func aRefusedRefreshTokenIsNeverSentAgain(_ answer: RefusalAnswer) async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt.advanced(by: .seconds(61))))
        try answer.script(on: fixture.sender)

        // Act
        let refused = await fixture.refresher.refreshIfDue()
        let afterTheRefusal = fixture.sender.requests(.refresh).count
        await fixture.time.advance(by: .seconds(30))
        let dueAgain = await fixture.refresher.refreshIfDue()
        let prepared = await fixture.refresher.prepareForRequests()
        let stageWhileUsable = try await fixture.stage()
        let rejected = await fixture.refresher.refresh(after: .initial, reported: .hard)
        let stage = try await fixture.stage()
        let row = try await fixture.row()

        // Assert
        #expect(refused == .attempted(.retryLater(answer.failure)))
        #expect(dueAgain == .notDue)
        #expect(prepared != .attempted(.refreshed(try CredentialGeneration(1))))
        #expect(stageWhileUsable == .active)
        #expect(rejected == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(stage == .softLoggedOut(.refreshTokenExpired))
        #expect(row.access == AccessToken("access-0"))
        #expect(fixture.sender.requests(.refresh).count - afterTheRefusal == 0)
        #expect(afterTheRefusal == 1)
    }
}

/// How a server refuses a refresh token.
enum RefusalAnswer: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// tuwunel: 401 `M_UNKNOWN_TOKEN` with `soft_logout: true`.
    case unknownTokenSoft
    /// Synapse: 403 `M_FORBIDDEN`, no `soft_logout`; `whoami` still accepts the access token.
    case forbidden

    /// The refresh's failure.
    var failure: NetworkFailure {
        switch self {
        case .unknownTokenSoft: .rejected(.unknownToken(.soft), status: 401)
        case .forbidden: .rejected(.forbidden, status: 403)
        }
    }

    /// Scripts the refusal, and for `forbidden` the `whoami` that accepts the access token, on `sender`.
    func script(on sender: ScriptedSender) throws {
        sender.script(.refresh, .failure(failure))
        if case .forbidden = self {
            sender.script(.getTokenOwner, .value(GetTokenOwnerResponse(userId: try UserId("@alice:example.org"))))
        }
    }

    /// The case name, so a failing case says which it was.
    var testDescription: String { rawValue }
}
