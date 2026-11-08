package import FabricCore
package import FabricE2EE
package import FabricRuntime

/// The one banner above the timeline (ES 1.8.11): of everything wrong, the most severe, with exactly one action.
///
/// Severity follows ES 1.8.11's order: storage, session, background delivery, connectivity (only after 3 s offline),
/// ownership blocked, sealing key waiting, identity changes. PN's `catchingUp` is progress, never a banner
/// (R2-PERFORMANCE-12), and a transient Keychain refusal is a waiting banner without a sign-in action (C56).
nonisolated package enum HealthBanner: Sendable, Equatable {
    /// The store cannot be written or failed an integrity check.
    case storage(StorageBanner)
    /// The session needs the user: soft logout, a revoked or retired device, a restriction, a newer build's stage.
    case session(SessionPresentation)
    /// Notifications may not arrive (PN's delivery problem of the agent or the account).
    case delivery(DeliveryProblem)
    /// No network for at least 3 s.
    case offline
    /// Another process holds the account and does not let go.
    case ownershipBlocked
    /// The sealing key cannot be read now; Fabric waits.
    case sealingKeyWaiting(Unavailability)
    /// The account's identity changed elsewhere (EI 1.23).
    case identityChanged(IdentityChange)

    /// The banner's one action.
    package var action: BannerAction {
        switch self {
        case .storage: .openSettings(.storage)
        case .session(.softLoggedOut): .reauthenticate
        case .session(.deviceRevoked), .session(.retired): .reviewRetiredSession
        case .session: .none
        case .delivery(.loginItemNeedsApproval), .delivery(.agentNotRunning), .delivery(.notificationsNotAuthorized): .openSettings(.notifications)
        case .delivery(.sessionEnded): .reauthenticate
        case .delivery: .none
        case .offline, .ownershipBlocked, .sealingKeyWaiting: .none
        case .identityChanged: .openSettings(.privacyAndSecurity)
        }
    }

    /// The banner the facts call for, or none.
    package static func select(_ facts: BannerFacts) -> BannerSelection {
        let candidates: [HealthBanner?] = [
            storage(of: facts.delivery), session(of: facts.session), delivery(of: facts.delivery), offline(facts.connectivity, now: facts.now),
            ownership(of: facts.delivery), sealingKey(of: facts), identity(of: facts.identity),
        ]
        return candidates.compactMap { $0 }.first.map(BannerSelection.banner) ?? .none
    }

    /// A storage problem of the account.
    private static func storage(of delivery: DeliveryHealth) -> HealthBanner? {
        switch delivery {
        case .degraded(.storageUnavailable(let problem)): .storage(.unavailable(problem))
        case .degraded(.storeIntegrity(let problem)): .storage(.integrity(problem))
        case .healthy, .catchingUp, .degraded: nil
        }
    }

    /// A session state that needs the user; a merely unavailable credential is the sealing-key banner instead.
    private static func session(of session: SessionPresentation) -> HealthBanner? {
        switch session {
        case .softLoggedOut, .deviceRevoked, .retired, .restricted, .unsupportedStage: .session(session)
        case .active, .credentialsUnavailable, .signingOut, .signingIn: nil
        }
    }

    /// A delivery problem not shown by a more specific banner.
    private static func delivery(of delivery: DeliveryHealth) -> HealthBanner? {
        switch delivery {
        case .degraded(.storageUnavailable), .degraded(.storeIntegrity), .degraded(.ownershipUnavailable), .degraded(.sealingKeyUnavailable):
            nil
        case .degraded(let problem): .delivery(problem)
        case .healthy, .catchingUp: nil
        }
    }

    /// The offline banner, after 3 s without a satisfied path.
    private static func offline(_ connectivity: ConnectivityFact, now: ContinuousClock.Instant) -> HealthBanner? {
        guard case .offline(let since) = connectivity, now - since >= offlineGrace else {
            return nil
        }
        return .offline
    }

    /// The ownership banner.
    private static func ownership(of delivery: DeliveryHealth) -> HealthBanner? {
        if case .degraded(.ownershipUnavailable) = delivery { .ownershipBlocked } else { nil }
    }

    /// The sealing-key banner, from the delivery health or the session's credential read.
    private static func sealingKey(of facts: BannerFacts) -> HealthBanner? {
        switch (facts.delivery, facts.session) {
        case (.degraded(.sealingKeyUnavailable(let reason)), _), (_, .credentialsUnavailable(let reason)): .sealingKeyWaiting(reason)
        case (.healthy, _), (.catchingUp, _), (.degraded, _): nil
        }
    }

    /// The identity banner.
    private static func identity(of identity: OwnIdentityState) -> HealthBanner? {
        if case .identityChanged(let change) = identity { .identityChanged(change) } else { nil }
    }

    /// How long Fabric is offline before the banner shows.
    package static let offlineGrace = Duration.seconds(3)
}

/// Everything the banner is chosen from.
nonisolated package struct BannerFacts: Sendable, Equatable {
    /// The account's session state.
    package let session: SessionPresentation
    /// PN's delivery health of the account (agent problems included).
    package let delivery: DeliveryHealth
    /// The network path.
    package let connectivity: ConnectivityFact
    /// The account's identity state.
    package let identity: OwnIdentityState
    /// Now, on the clock `connectivity` was observed on.
    package let now: ContinuousClock.Instant

    /// Facts from their parts.
    package init(
        session: SessionPresentation, delivery: DeliveryHealth, connectivity: ConnectivityFact, identity: OwnIdentityState,
        now: ContinuousClock.Instant
    ) {
        self.session = session
        self.delivery = delivery
        self.connectivity = connectivity
        self.identity = identity
        self.now = now
    }
}

/// Whether a satisfied network path exists.
nonisolated package enum ConnectivityFact: Sendable, Equatable {
    /// A path is satisfied.
    case online
    /// No path has been satisfied since this instant.
    case offline(since: ContinuousClock.Instant)
}

/// A storage banner.
nonisolated package enum StorageBanner: Sendable, Equatable {
    /// The store cannot be written (disk full, read-only for a newer schema, damaged).
    case unavailable(StorageProblem)
    /// Rollback, copy or key loss was detected.
    case integrity(StoreIntegrityProblem)
}

/// What a banner's button does.
nonisolated package enum BannerAction: Sendable, Equatable {
    /// No button: Fabric waits by itself.
    case none
    /// Opens a Settings pane (the background-delivery fix, storage recovery, security).
    case openSettings(SettingsPane)
    /// Re-authenticates as the same user and device.
    case reauthenticate
    /// Opens the retired-session sheet.
    case reviewRetiredSession
}

/// The banner chosen, or none.
nonisolated package enum BannerSelection: Sendable, Equatable {
    /// Nothing is wrong enough to show.
    case none
    /// This banner.
    case banner(HealthBanner)
}
