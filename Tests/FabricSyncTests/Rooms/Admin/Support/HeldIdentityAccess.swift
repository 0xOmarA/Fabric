import FabricAPI
import FabricCore

/// An identity session that already holds one token at one server (EI 1.37), for the room-administration kinds whose
/// third-party invitation takes `id_server` and `id_access_token` from the session when the request is made: the
/// homeserver request is the subject there, so the identity server itself is never contacted.
struct HeldIdentityAccess: IdentityAccess {
    /// The server and token handed out.
    let held: IdentityServerCredentials

    /// A session holding `token` at `server`.
    init(server: IdentityServerURL, token: String) {
        held = IdentityServerCredentials(server: server, token: IdentityAccessToken(token))
    }

    /// The held credentials, whatever the interaction, as a session with a token answers.
    func credentials(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerCredentials {
        held
    }

    /// Never asked by the room-administration kinds, which only name the identity server to the homeserver; a call
    /// fails as a local fault so a test that reached it sees its intent fail.
    func send<E: IdentityServiceEndpoint>(_ endpoint: E, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
    {
        throw .network(.localFault(.unclassifiedTransportOutcome))
    }
}
