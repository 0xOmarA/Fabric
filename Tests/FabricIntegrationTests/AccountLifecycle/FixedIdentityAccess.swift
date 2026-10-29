import FabricAPI
import FabricCore

/// An identity session that holds one token at one server, for the integration harness's 3PID binding: the
/// homeserver's refusal of the bind is the subject there, so the identity server is never contacted (EI 1.37).
struct FixedIdentityAccess: IdentityAccess {
    /// The server and token handed out.
    let credentials: IdentityServerCredentials

    /// A session holding `token` at `server`.
    init(server: String, token: String) throws {
        credentials = IdentityServerCredentials(server: try IdentityServerURL(validating: server), token: IdentityAccessToken(token))
    }

    /// The fixed credentials.
    func credentials(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerCredentials {
        credentials
    }

    /// Never asked by the bind.
    func send<E: IdentityServiceEndpoint>(_ endpoint: E, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
    {
        throw .network(.localFault(.unclassifiedTransportOutcome))
    }
}
