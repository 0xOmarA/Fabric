package import FabricAPI
internal import FabricCore
internal import os

/// What the registration probe learned (DESIGN 3.22.5, route 3 of Create Account…): neither `GET /login` nor
/// `GET /versions` says whether a server accepts new accounts, so the sign-in page asks `POST /register` itself, with
/// the body `{}`, no `auth` and no access token, the first request the UIA API asks a client to make. A definitive
/// answer is kept for the server while the sign-in window is open; a temporary one is retried under the probe rule
/// (`ProbeDelay`).
package enum RegistrationProbeAnswer: Sendable, Equatable {
    /// A 401 with `flows`: registration is open, and the Create Account page's stages follow these flows.
    case offered(RegistrationOffer)
    /// A definitive answer that registration is closed: a 403 (`M_FORBIDDEN`, "the homeserver does not permit
    /// registering the account"), a 401 without flows, a 2xx (which a UIA endpoint never gives without `auth`) or any
    /// other 4xx. Create Account… is not drawn.
    case notOffered
    /// No definitive answer yet; Create Account… waits, disabled, while the probe is retried.
    case temporary(ProbeDelay)

    /// The answer a failed probe stands for.
    init(_ failure: NetworkFailure) {
        if let delay = ProbeDelay(failure) {
            self = .temporary(delay)
            return
        }
        switch failure {
        case .interactiveAuthRequired(let challenge):
            self = challenge.flows.isEmpty ? .notOffered : .offered(RegistrationOffer(flows: challenge.flows))
        case .rejected(let kind, let status):
            Log.identity.info(
                "registration probe refused: \(String(describing: kind), privacy: .public) with status \(status, privacy: .public)")
            self = .notOffered
        case .localFault(let fault):
            Log.identity.fault("registration probe not sent: \(String(describing: fault), privacy: .public)")
            self = .notOffered
        case .authentication, .protocolViolation, .rateLimited, .connectivity, .outcomeUnknown, .serverUnavailable, .cancelled:
            self = .notOffered
        }
    }
}

/// An open registration: the flows the probe's 401 listed, which the Create Account page's stages follow.
package struct RegistrationOffer: Sendable, Equatable {
    /// The flows, in the server's order; never empty.
    package let flows: [UIAFlow]

    /// An offer of `flows`.
    package init(flows: [UIAFlow]) {
        self.flows = flows
    }
}

/// The registration probe of the sign-in page (DESIGN 3.22.5): `POST /register` with `{}`, no `auth` and no access
/// token, sent by `SignInModel` only after discovery (so after `GET /login` and `GET /auth_metadata` answered) and only
/// where the legacy form is the page's way to create an account.
package struct RegistrationProbe: Sendable {
    /// The coordinator.
    private let sender: any RequestSender

    /// A probe through `sender`.
    package init(sender: any RequestSender) {
        self.sender = sender
    }

    /// Whether `homeserver` accepts new accounts through the legacy form, and with which flows.
    package func probe(on homeserver: HomeserverURL, whenOffline: OfflineBehavior) async -> RegistrationProbeAnswer {
        do throws(NetworkFailure) {
            _ = try await sender.send(
                Register(request: RegisterRequest()), scope: .anonymous(homeserver),
                options: SendOptions(priority: .userInitiated, whenOffline: whenOffline, trace: .random()))
        } catch {
            return RegistrationProbeAnswer(error)
        }
        Log.identity.error("registration probe answered 2xx without auth; Create Account is not drawn")
        return .notOffered
    }
}

/// Why the registration probe of the sign-in page has no definitive answer yet, which decides when it is sent again
/// (DESIGN 3.22's probe rule).
package enum ProbeDelay: Sendable, Equatable {
    /// 429 or `M_LIMIT_EXCEEDED`: again after the server's delay, or 5 s when it gave none.
    case rateLimited(retryAfter: Duration?)
    /// 5xx, a lost connection, or no answer within the probe's 5 s: again after 5, 15 and 45 s.
    case unavailable
    /// The Mac has no network path: again when the network returns.
    case offline

    /// The delay `failure` stands for when it is a temporary answer (a rate limit, a 5xx, a lost connection, an
    /// outcome the transport cannot know, a cancelled request or no network path); `nil` for a definitive one.
    init?(_ failure: NetworkFailure) {
        switch failure {
        case .rateLimited(let retryAfter):
            self = .rateLimited(retryAfter: retryAfter)
        case .connectivity(.noPath):
            self = .offline
        case .connectivity, .outcomeUnknown, .serverUnavailable, .cancelled:
            self = .unavailable
        case .interactiveAuthRequired, .rejected, .authentication, .protocolViolation, .localFault:
            return nil
        }
    }
}
