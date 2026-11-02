/// How an owner posts the ledger's notices (agent access 2.4, CR-W12-59): a value beside the access profile, chosen by
/// the process's standing for each episode.
///
/// A `silent` owner runs sync, decryption, intents and token refresh as any owner does, but the ledger decides every
/// candidate as if "Notifications on this Mac" were off (`suppressed(.deviceDeliveryOff)`, each room's horizon
/// advanced), so the poster and the reconciler present nothing and turning background delivery on later never posts
/// what a silent owner placed. It is the agent's profile while it serves agent access on demand with background
/// delivery off. Agent access's own notices are not the ledger's and do not follow it (agent access 2.7).
package enum PostingProfile: Sendable, Hashable {
    /// The ledger presents as the account's notification preferences say.
    case standard
    /// The ledger presents nothing; every candidate is suppressed with the horizon advanced.
    case silent

    /// The device delivery the ledger applies under this profile for an account whose preference is `stored`.
    package func delivery(applying stored: DeviceDelivery) -> DeviceDelivery {
        switch self {
        case .standard: stored
        case .silent: .off
        }
    }
}
