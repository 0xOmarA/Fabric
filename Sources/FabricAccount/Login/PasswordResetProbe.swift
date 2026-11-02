internal import FabricAPI
internal import FabricCore
internal import os

/// The media a server resets a forgotten password by, read from the flows the reset probe's 401 lists: the
/// sign-in page draws "Forgot Password?" only for a server with at least one, and the reset page's field follows
/// them (DESIGN 3.22), so the user is never asked for a contact the server cannot reset by.
package enum ResetMedia: Sendable, Equatable {
    /// Only an email address (`m.login.email.identity`).
    case email
    /// Only a phone number (`m.login.msisdn`).
    case phone
    /// Either.
    case emailAndPhone

    /// The media of `challenge`: a medium counts when a flow is made of its identity stage alone (stages already
    /// completed aside), since `PasswordReset` answers exactly that stage and nothing else; `nil` when neither does.
    init?(_ challenge: UIAChallenge) {
        let email = PasswordReset.offers(challenge, stage: .emailIdentity)
        let phone = PasswordReset.offers(challenge, stage: .msisdn)
        switch (email, phone) {
        case (true, true): self = .emailAndPhone
        case (true, false): self = .email
        case (false, true): self = .phone
        case (false, false): return nil
        }
    }

    /// Whether the reset takes an email address.
    package var acceptsEmail: Bool {
        switch self {
        case .email, .emailAndPhone: true
        case .phone: false
        }
    }

    /// Whether the reset takes a phone number.
    package var acceptsPhone: Bool {
        switch self {
        case .phone, .emailAndPhone: true
        case .email: false
        }
    }
}

/// What the reset probe learned (DESIGN 3.22's probe rule): a definitive answer the sign-in sheet keeps for the
/// server, or a temporary one it retries.
package enum ResetProbeAnswer: Sendable, Equatable {
    /// A 401 whose flows the reset can finish: "Forgot Password?" is drawn for these media.
    case offered(ResetMedia)
    /// A definitive answer without such flows (a 401 with other flows or none, a 403, a 2xx, any other 4xx, or a
    /// 400 that refuses the probe's own body, which is logged as a fault): no link.
    case notOffered
    /// No definitive answer yet; the link waits, disabled, while the probe is retried.
    case temporary(ProbeDelay)

    /// The answer a failed probe stands for. A 400 refusing the body (`M_BAD_JSON`, `M_NOT_JSON`,
    /// `M_MISSING_PARAM`, `M_WEAK_PASSWORD`) means the probe, not the server, is wrong: it draws no link and is
    /// logged as a fault. Which answers are temporary is the probe rule's (`ProbeDelay`), shared with the
    /// registration probe.
    init(_ failure: NetworkFailure) {
        if let delay = ProbeDelay(failure) {
            self = .temporary(delay)
            return
        }
        switch failure {
        case .interactiveAuthRequired(let challenge):
            self = ResetMedia(challenge).map(Self.offered) ?? .notOffered
        case .rejected(let kind, let status):
            switch kind {
            case .badJson, .notJson, .missingParam, .weakPassword:
                Log.identity.fault(
                    "reset probe body refused: \(String(describing: kind), privacy: .public) with status \(status, privacy: .public)")
            default:
                break
            }
            self = .notOffered
        case .localFault(let fault):
            Log.identity.fault("reset probe not sent: \(String(describing: fault), privacy: .public)")
            self = .notOffered
        case .authentication, .protocolViolation, .rateLimited, .connectivity, .outcomeUnknown, .serverUnavailable, .cancelled:
            self = .notOffered
        }
    }
}

/// Why a probe of the sign-in page (the reset probe, the registration probe) has no definitive answer yet, which
/// decides when it is sent again: DESIGN 3.22's one probe rule, which both probes follow.
package enum ProbeDelay: Sendable, Equatable {
    /// 429 or `M_LIMIT_EXCEEDED`: again after the server's delay, or 5 s when it gave none.
    case rateLimited(retryAfter: Duration?)
    /// 5xx, a lost connection, or no answer within the probe's 5 s: again after 5, 15 and 45 s.
    case unavailable
    /// The Mac has no network path: again when the network returns.
    case offline

    /// The delay `failure` stands for when it is a temporary answer (a rate limit, a 5xx, a lost connection, an
    /// outcome the transport cannot know, a cancelled request or no network path); `nil` for a definitive one, which
    /// each probe reads in its own way.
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

/// The `new_password` of a reset probe: `password_management.yaml` requires the member, so the probe's body is
/// `{"new_password": …}` and never `{}`, which a server that checks the body before the UIA step would answer with a
/// 400 that hides a reset it offers. 32 characters from the system's cryptographic generator, with upper- and
/// lower-case letters, digits and a symbol, so a server that checks strength first finds it strong. It can never
/// take effect (a request with neither an access token nor `auth` names no account) and is never stored, logged or
/// reused.
enum ResetProbePlaceholder {
    /// The letters, digits and symbols it draws from, by class.
    private static let classes: [[Character]] = [
        Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ"), Array("abcdefghijklmnopqrstuvwxyz"), Array("0123456789"), Array("!#%+-.:=?@_~"),
    ]
    /// The length.
    static let length = 32

    /// A fresh placeholder: one character of each class, the rest from all of them, in random order.
    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        let all = classes.flatMap(\.self)
        var characters = classes.compactMap { $0.randomElement(using: &generator) }
        while characters.count < length {
            if let next = all.randomElement(using: &generator) {
                characters.append(next)
            }
        }
        characters.shuffle(using: &generator)
        return String(characters)
    }
}
