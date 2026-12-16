import FabricAPI
import FabricCore
@testable import FabricE2EE
import FabricWork
import Testing

/// EI's reading of a network failure for its remote steps (backbone 5.1; EI 1.11; CR-W0-17): an account the server
/// locked or suspended parks the refused intent `accountRestricted`, with the reason, instead of the bare `needsUser`
/// class; the other authentication failures and an interactive-auth challenge keep their meaning.
struct RestrictedRemoteFailureTests {
    /// `M_USER_SUSPENDED` and `M_USER_LOCKED` become `needsUser(.accountRestricted)`.
    @Test func suspendedOrLockedRequestParksAccountRestricted() {
        let suspended = NetworkFailure.authentication(.accountRestricted(.suspended, reason: nil))
        let locked = NetworkFailure.authentication(.accountRestricted(.locked, reason: nil))

        let mapped = [RemoteFailure(e2ee: suspended), RemoteFailure(e2ee: locked)]

        #expect(mapped == [.needsUser(.accountRestricted), .needsUser(.accountRestricted)])
    }

    /// A challenge, which no E2EE request can satisfy, stays permanent, and a rejected token keeps its credential
    /// class: only the restriction changed.
    @Test func interactiveAuthAndRejectedTokenKeepTheirMapping() throws {
        let challenge = UIAChallenge(session: try UIASessionID("session"), flows: [UIAFlow(stages: [.password])])
        let token = NetworkFailure.authentication(.tokenRejected(generation: .initial, softLogout: .soft))

        let mapped = [RemoteFailure(e2ee: .interactiveAuthRequired(challenge)), RemoteFailure(e2ee: token)]

        #expect(mapped == [.classified(.permanent), .classified(.credentialsRejected)])
    }
}
