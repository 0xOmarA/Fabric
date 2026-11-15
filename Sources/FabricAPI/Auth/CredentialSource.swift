package import FabricCore

/// The generation of an account's stored token pair: +1 in the transaction that stores new tokens (EI 1.10).
/// Requests carry the generation they were sent with, so a 401 for an older generation re-reads the
/// credentials instead of refreshing a token that was already replaced (C57).
package struct CredentialGeneration: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The counter value, never negative.
    package let value: Int64

    /// Validates a generation read from storage; negative values are refused.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// The generation of a token pair that was never rotated.
    package static let initial = CredentialGeneration(validated: 0)

    /// The generation after one more token rotation.
    package func next() throws(CounterError) -> CredentialGeneration {
        guard value < Int64.max else {
            throw .exhausted
        }
        return CredentialGeneration(validated: value + 1)
    }

    /// Orders by value.
    package static func < (lhs: CredentialGeneration, rhs: CredentialGeneration) -> Bool { lhs.value < rhs.value }

    /// The decimal value.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// The access of one stored token (`credentials.access`, EI 1.36): FabricAccount maps its `AccountAccess` onto it as it
/// maps stages onto `SignedOutReason`, because FabricAccount sits above FabricAPI and the coordinator needs only to know
/// which requests may carry the token (ES 1.3.7).
package enum TokenAccess: Sendable, Hashable {
    /// Any operation may carry the token.
    case member
    /// Only the operations of `guest_access.md` carry it (ES 1.2.7); also any code this build does not know.
    case guest
}

/// What a requester can use now (EI 1.10).
package enum CredentialRead: Sendable {
    /// A token with the generation it belongs to and its access; requests carry the generation, and a guest token's
    /// requests follow ES 1.3.7's guest rule.
    case token(AccessToken, CredentialGeneration, TokenAccess)
    /// The sealing key is not available, so the sealed token cannot be read, or the store holding it failed
    /// (`Unavailability.storeFailed`, backbone 10.5); requests wait for the next credential change and never
    /// fail into a sign-in prompt (C56, C99).
    case unavailable(Unavailability)
    /// No token can be attached because of the account's stage.
    case notSignedIn(SignedOutReason)
}

/// Why an account has no usable token. EI maps its `AccountStage` onto these cases, because FabricAccount
/// sits above FabricAPI and the transport only needs to know that nothing can be sent.
package enum SignedOutReason: Sendable, Hashable {
    /// Login is still creating the store.
    case creating
    /// The server asked for re-authentication on the same device (`soft_logout`).
    case softLoggedOut
    /// The store is retired: the device was revoked or the keys are gone.
    case retired
    /// The user chose to sign out; the journal runs.
    case loggingOut
    /// A stage this build does not know, written by a newer build (backbone 3.8).
    case unrecognizedStage
}

/// A token the server rejected, with what the coordinator knows about it.
package struct TokenRejection: Sendable, Hashable {
    /// The account whose token was rejected.
    package let account: AccountKey
    /// The generation of the rejected token.
    package let generation: CredentialGeneration
    /// The `soft_logout` flag of the rejection.
    package let softLogout: SoftLogout

    /// A rejection of `generation` of `account`.
    package init(account: AccountKey, generation: CredentialGeneration, softLogout: SoftLogout) {
        self.account = account
        self.generation = generation
        self.softLogout = softLogout
    }
}

/// Where the coordinator reads tokens and who it tells about rejected ones: declared here, implemented by
/// `CredentialStore` in FabricAccount (EI 1.10). The coordinator never refreshes and never deletes; it only
/// asks and acts on the answer.
package protocol CredentialSource: Sendable {
    /// The credentials the account can use now.
    func current(for account: AccountKey) async -> CredentialRead
    /// The credentials a request carries now (EI 1.10): as `current(for:)`, except that the owner first refreshes a token
    /// its clock shows past its whole lifetime, so the request carries the new one instead of spending a certain
    /// rejection, and every request that reads meanwhile waits for that one refresh.
    func usable(for account: AccountKey) async -> CredentialRead
    /// Reports a rejected token and returns what to do about it: the owner re-reads and refreshes once, a
    /// reader waits for the owner.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery
    /// Reports that a request resent with the newer token after a rejection was accepted with `generation`
    /// (EI 1.10): the token a refusal led to works, so a later rejection of it is an expiry, not a server that
    /// refuses every fresh token.
    func resentTokenAccepted(_ account: AccountKey, generation: CredentialGeneration) async
    /// The generations of the account's credentials as they change, so a request waiting for a token (or
    /// for the owner's refresh) resumes on the change.
    ///
    /// The stream yields only what happens after the subscription, never a replay of the generation last
    /// seen: every newly committed generation, and the current generation once more when a credential that
    /// read `unavailable` becomes readable at the same generation (the Keychain unlocks, the account is
    /// attached again). Without that second signal a request waiting through a locked Keychain would never
    /// resume, because an unlock commits no new generation. A consumer subscribes before it reads
    /// `current(for:)`, so no change between the read and the wait is lost, keeps one subscription for the
    /// whole wait, and treats a repeated element as one reason to read again, never as a token. This
    /// contract was stated through backbone 10.5 when W3.1's coordinator was found re-subscribing to a
    /// replaying stream and re-reading in a loop while the Keychain stayed locked (ES 1.3.9).
    ///
    /// The stream is a `TrackedStream` (backbone 3.7, CR-W13-19), so a request parked on it is idle to a manual clock
    /// and the announcement that wakes it counts it busy first.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration>
}

extension CredentialSource {
    /// A source that keeps no refusal history takes nothing from an accepted resend.
    package func resentTokenAccepted(_ account: AccountKey, generation: CredentialGeneration) async {}

    /// A source that keeps no schedule hands out what it reads.
    package func usable(for account: AccountKey) async -> CredentialRead {
        await current(for: account)
    }
}
