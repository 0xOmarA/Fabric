package import FabricAPI
internal import FabricCore
internal import FabricWork

/// The identity server credentials a third-party invitation is sent with (`invite_3pid.yaml`: `id_server` and
/// `id_access_token`, both required; EI 1.37): taken from the account's identity session when the request is made,
/// never from a payload, with nobody at hand to ask for terms.
enum IdentityInviteCredentials {
    /// The session's credentials, which must be for `server`, the identity server the address was looked up at; a
    /// refusal ends the step with its code (`IdentityRefusal`), a failed request with its classification.
    static func credentials(for server: IdentityServerURL, from reach: IdentityReach, trace: TraceID) async throws(RemoteFailure)
        -> IdentityServerCredentials
    {
        guard case .session(let identity) = reach else {
            throw try refusal(IdentityRefusal.identityServerNotChosen)
        }
        let credentials: IdentityServerCredentials
        do {
            credentials = try await identity.credentials(interaction: .none, trace: trace)
        } catch {
            switch error {
            case .network(let failure): throw RemoteFailure(failure)
            case .storeUnavailable: throw .classified(.storageTransient)
            case .notYetKnown, .unanswered, .disabled, .misconfigured, .termsRequired, .termsDeclined, .notRegistered:
                throw try refusal(error.refusalCode ?? IdentityRefusal.identityServerNotChosen)
            }
        }
        guard credentials.server == server else {
            throw try refusal(IdentityRefusal.identityServerChanged)
        }
        return credentials
    }

    /// The rejection of `code`.
    private static func refusal(_ code: String) throws(RemoteFailure) -> RemoteFailure {
        guard let errorCode = try? ErrorCode(code) else {
            throw .classified(.localFault)
        }
        return .rejected(errorCode)
    }
}

/// What a room-administration request needs from the identity session.
enum InviteCredentials: Sendable {
    /// Nothing: every action but a third-party invitation.
    case notNeeded
    /// The identity server's credentials of a third-party invitation.
    case identity(IdentityServerCredentials)
}
