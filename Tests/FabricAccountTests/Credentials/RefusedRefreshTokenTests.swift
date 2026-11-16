import FabricAPI
import FabricAccount
import FabricCore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// A refresh the server refuses with 401 or 403 is final for that refresh token (EI 1.10): sending it again cannot
/// succeed, so the refresher forgets it in the stored credential, where every later owner reads a pair without one;
/// the access token is used while it still works, and its first rejection ends the session softly, keeping the store.
/// tuwunel refuses with 401 and `soft_logout`; Synapse with 403 `M_FORBIDDEN` and no `soft_logout`, after which
/// `whoami` still accepts the access token.
@Suite(.scratchDirectory)
struct RefusedRefreshTokenTests {
    /// The proactive refresh at half-life is refused. Afterwards nothing sends a refresh token again: not this owner's
    /// next due check, not a second owner over the same store (another process, as the agent taking over), not its
    /// start-up replay, not the rejection of the access token, which ends the session softly instead. One refresh
    /// request in all, the stored pair has no refresh token and is marked `refused`, the account is active until that
    /// rejection, and the second owner ends it as `refreshTokenExpired`, the cause the first one saw, although it never
    /// saw the refusal itself.
    @Test(arguments: RefusalAnswer.allCases)
    func aRefusedRefreshTokenIsNeverSentAgainByAnyOwner(_ answer: RefusalAnswer) async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        fixture.estimate.observe(.known(RefresherFixture.issuedAt.advanced(by: .seconds(61))))
        try answer.script(on: fixture.sender)

        // Act
        let refused = await fixture.refresher.refreshIfDue()
        let afterTheRefusal = fixture.sender.requests(.refresh).count
        let row = try await fixture.row()
        await fixture.time.advance(by: .seconds(30))
        let dueAgain = await fixture.refresher.refreshIfDue()
        let next = try await fixture.nextOwner()
        next.estimate.observe(.known(RefresherFixture.issuedAt.advanced(by: .seconds(91))))
        let prepared = await next.refresher.prepareForRequests()
        let dueForTheNextOwner = await next.refresher.refreshIfDue()
        let stageWhileUsable = try await fixture.stage()
        let rejected = await next.refresher.refresh(after: .initial, reported: .soft)
        let stage = try await fixture.stage()

        // Assert
        #expect(refused == .attempted(.retryLater(answer.failure)))
        #expect(afterTheRefusal == 1)
        #expect(row.refresh == .notIssued)
        #expect(row.refreshState == .refused)
        #expect(row.access == AccessToken("access-0"))
        #expect(dueAgain == .notDue)
        #expect(prepared == .unchanged)
        #expect(dueForTheNextOwner == .notDue)
        #expect(stageWhileUsable == .active)
        #expect(rejected == .ended(.softLoggedOut(.refreshTokenExpired)))
        #expect(stage == .softLoggedOut(.refreshTokenExpired))
        #expect(fixture.sender.requests(.refresh).count - afterTheRefusal == 0)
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
