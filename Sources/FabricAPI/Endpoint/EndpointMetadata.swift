/// HTTP method of an operation.
package enum HTTPMethod: String, Sendable, Hashable, CaseIterable {
    /// `GET`.
    case get = "GET"
    /// `PUT`.
    case put = "PUT"
    /// `POST`.
    case post = "POST"
    /// `DELETE`.
    case delete = "DELETE"
}

/// What repeating a request does on the server. Drives classification of lost responses (backbone 5.1)
/// and which requests the coordinator may retry or share.
package enum EffectClass: String, Sendable, Hashable, CaseIterable {
    /// No server-side effect: every GET, and the POSTs the spec defines as queries (`queryKeys`, `search`,
    /// `queryPublicRooms`, `searchUserDirectory`).
    case read
    /// Repeating has the same effect as doing it once: PUT with a transaction ID, value PUTs, DELETEs,
    /// membership POSTs (backbone 4.5).
    case idempotentWrite
    /// Repeating may duplicate or alter the effect: `createRoom`, `register`, `login`, `refresh`,
    /// `uploadContent`, `createContent`, `claimKeys`, `upgradeRoom`, `generateLoginToken`,
    /// `requestOpenIdToken`.
    case nonIdempotentWrite
}

/// How an operation authenticates.
package enum AuthRequirement: String, Sendable, Hashable, CaseIterable {
    /// No token is sent (`getLoginFlows`, `getWellknown`, `getAuthMetadata`, registration UIA).
    case none
    /// A token is sent when the scope has one (`getPublicRooms`, `getUserProfile`; `getVersions`, whose answer
    /// may hold per-user features, versions.yaml:37-40, so an account's refresh sends it and discovery does not).
    case optionalToken
    /// The access token is required.
    case accessToken
    /// The identity server's own token is required (identity-service-api.md "Authentication"): sent as
    /// `Authorization: Bearer` from an `identityServer` scope only, never the homeserver's token and never the
    /// deprecated `access_token` query parameter.
    case identityToken
}

/// The coordinator's concurrency pool a request belongs to (ES 1.3.5); the classes DC's requests use
/// (20-data-core 21.4) plus keys, media and authentication. Not a pause domain: a 429 pauses only its
/// operation, because servers limit operations separately (attack R2-PERFORMANCE-13).
package enum RateClass: String, Sendable, Hashable, CaseIterable {
    /// The `/sync` long poll; one per account by construction (backbone 2.6).
    case sync
    /// Room-scoped side effects: event sends, receipts, typing, membership, state, account data, profile.
    case send
    /// Back- and forward-pagination, context, relations, threads.
    case pagination
    /// Reads by ID or key: events, state, members, hierarchy, profiles, summaries, directory, server facts.
    case fetch
    /// Device keys, claims, uploads, signatures, to-device, key backup (EI).
    case keys
    /// Bootstrap chunks, back-fill, server search, pruning.
    case maintenance
    /// Media and preview downloads.
    case mediaDownload
    /// Media uploads.
    case mediaUpload
    /// Discovery, login, registration, refresh, OAuth token and logout requests.
    case authentication
}

/// How long a request may wait for bytes (E10: `URLRequest.timeoutInterval` is a first-byte and idle
/// deadline). A first-byte deadline must cover what the server does before its first byte: waiting (long
/// polls) or computing (tuwunel builds a whole `/sync` response before sending anything, backbone F21,
/// attack R1-P1). No profile has a total deadline.
package enum TimeoutProfile: Sendable, Hashable {
    /// First byte and idle deadline 30 s.
    case standard
    /// Long poll that asks the server to wait: first-byte deadline is the server timeout plus 15 s at
    /// attempt 0 (C52), and the server timeout plus 120 s x 2^(attempt - 1), capped at 15 minutes, for the
    /// repeat after `attempt` consecutive first-byte timeouts from the same `since` (DC 6.3 step 3); idle
    /// 60 s after the first byte. Only the deadline grows: for epochs, yields and health a repeat is a long
    /// poll like any other (ES 1.3.7).
    case longPoll(serverTimeout: Duration, attempt: Int)
    /// A request that makes the server compute a large response (`/sync` with `timeout=0`, the skeleton,
    /// bootstrap chunks, `GET /state` of a large room, a history page `/messages`): first-byte deadline 120 s x 2^attempt, capped at
    /// 15 minutes, where `attempt` counts consecutive first-byte timeouts of the same request kind and
    /// resets on any success; idle 60 s after the first byte.
    case computed(attempt: Int)
    /// Uploads and downloads: idle deadline 60 s while bytes flow (C82, C91).
    case transfer
    /// Discovery and login probes: 30 s first byte, cancellable by the user (A9).
    case discovery
    /// An answer that carries a pair of tokens in exchange for a single-use one (`POST /refresh`, an OAuth token
    /// endpoint): first byte 120 s, idle 30 s. Once the server has answered, the token sent is spent; resending it is
    /// tolerated only within the server's reuse grace (tuwunel's default is 15 s, and a reuse after it removes the
    /// device), so a slow answer is waited for instead of being given up after 30 s and the token resent (EI 1.10).
    case tokenRotation
}

/// How a request's first-byte deadline follows from its profile; the one place the numbers of
/// `TimeoutProfile` become durations, so the coordinator and its tests read the same table.
extension TimeoutProfile {
    /// The longest a first byte may take.
    package var firstByteDeadline: Duration {
        switch self {
        case .standard, .discovery:
            .seconds(30)
        case .tokenRotation:
            .seconds(120)
        case .longPoll(let serverTimeout, let attempt):
            Self.longPollDeadline(serverTimeout: serverTimeout, attempt: attempt)
        case .computed(let attempt):
            Self.computedDeadline(attempt: attempt)
        case .transfer:
            .seconds(60)
        }
    }

    /// The longest the connection may stay silent once bytes flow.
    package var idleDeadline: Duration {
        switch self {
        case .standard, .discovery, .tokenRotation:
            .seconds(30)
        case .longPoll, .computed, .transfer:
            .seconds(60)
        }
    }

    /// The 15-minute ceiling of every growing deadline.
    private static let ceiling = Duration.seconds(900)

    /// The server timeout plus 15 s at attempt 0, then plus 120 s x 2^(attempt - 1), the whole deadline
    /// capped at the ceiling (DC 6.3 step 3).
    private static func longPollDeadline(serverTimeout: Duration, attempt: Int) -> Duration {
        guard attempt > 0 else {
            return serverTimeout + .seconds(15)
        }
        return min(ceiling, serverTimeout + .seconds(120) * (1 << min(attempt - 1, 10)))
    }

    /// 120 s x 2^attempt up to the ceiling; the exponent stops at 10 so the shift never overflows.
    private static func computedDeadline(attempt: Int) -> Duration {
        min(ceiling, .seconds(120) * (1 << min(max(attempt, 0), 10)))
    }
}
