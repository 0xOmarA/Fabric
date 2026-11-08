import FabricAPI
import FabricCore
import Synchronization

/// An identity session that answers `credentials` as scripted and records each call: a server and token, or a refusal.
/// The account operations take only these from it (EI 1.37); the session itself is tested in FabricRuntimeTests.
final class IdentityAccessDouble: IdentityAccess, Sendable {
    /// The answer to `credentials`.
    private let answer: Mutex<Result<IdentityServerCredentials, IdentityAccessFailure>>
    /// How many times `credentials` was asked.
    private let calls = Mutex(0)

    /// A session answering `answer`.
    init(_ answer: Result<IdentityServerCredentials, IdentityAccessFailure>) {
        self.answer = Mutex(answer)
    }

    /// A session holding `token` at `server`.
    convenience init(server: String, token: String) throws {
        self.init(.success(IdentityServerCredentials(server: try IdentityServerURL(validating: server), token: IdentityAccessToken(token))))
    }

    /// Changes the answer.
    func answer(_ result: Result<IdentityServerCredentials, IdentityAccessFailure>) {
        answer.withLock { $0 = result }
    }

    /// The calls of `credentials` so far.
    var credentialCalls: Int {
        calls.withLock { $0 }
    }

    /// The scripted answer.
    func credentials(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerCredentials {
        calls.withLock { $0 += 1 }
        return try answer.withLock { $0 }.get()
    }

    /// Not used by the operations under test.
    func send<E: IdentityServiceEndpoint>(_ endpoint: E, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
    {
        throw .network(.localFault(.unclassifiedTransportOutcome))
    }
}
