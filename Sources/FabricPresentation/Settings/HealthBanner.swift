package import FabricCore
internal import FabricAPI
package import FabricE2EE
package import FabricRuntime
package import FabricSync
package import FabricWork
package import Foundation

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
    /// This process has not opened the account yet (a new account between sign-in and ownership); Fabric waits for
    /// nothing but itself.
    case openingAccount
    /// The account's identity changed elsewhere (EI 1.23).
    case identityChanged(IdentityChange)
    /// This Mac is not verified, so it cannot read encrypted history or be trusted by others (`end_to_end_encryption.md`:
    /// clients "SHOULD encourage users to cross-sign their devices ... when logging in a new device").
    case thisMacUnverified
    /// The account has an identity and no recovery, so losing its devices loses its encrypted messages (clients "SHOULD
    /// encourage users to set up their Secret Storage").
    case recoveryNotSetUp
    /// The identity's setup started after sign-in waits for the person: the server asked for their password or a
    /// single sign-on before its first upload (`IdentityPublishing.waitingForYou`), and Fabric can answer it.
    case identitySetupNeedsYou
    /// Recovery is set up with the key this Mac made, which the person has not confirmed they saved: until they do, the key
    /// is kept sealed here and the reminder offers it again.
    case recoveryKeyNotSaved
    /// This Mac is verified and the account has key storage, but this Mac does not hold the key backup's key, so the
    /// backup is never read here and messages from before this Mac wait on other devices one request at a time (the
    /// owner's report of 2026-11-17): the recovery key restores them.
    case backupKeyNotHere
    /// The server refused a change of the person's settings while no pane followed it (DC 13.2, C54): a tier-2 line the
    /// person closes, which stays this launch so a refusal is never lost to a closed pane (`RefusedDocumentEdits`).
    case changeNotSaved(RefusedChange)
    /// A forward whose originating conversation or thread is no longer visible.
    case forwardFailure(ForwardFailureNotice)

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
        case .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount: .none
        case .identityChanged, .thisMacUnverified, .recoveryNotSetUp, .recoveryKeyNotSaved, .backupKeyNotHere, .identitySetupNeedsYou:
            .openSettings(.privacyAndSecurity)
        case .changeNotSaved: .none
        case .forwardFailure(let notice): notice.offersRetry ? .retryForward(notice.id) : .none
        }
    }

    /// The banner the facts call for, or none.
    package static func select(_ facts: BannerFacts) -> BannerSelection {
        let candidates: [HealthBanner?] = [
            facts.problems.lazy.compactMap { storage(of: $0, opening: facts.opening) }.first, session(of: facts.session), facts.problems.lazy.compactMap(delivery(of:)).first,
            offline(facts.connectivity, now: facts.now), ownership(of: facts), sealingKey(of: facts), opening(of: facts),
            identity(of: facts.identity), encryptionSetup(of: facts),
        ]
        return candidates.compactMap { $0 }.first.map(BannerSelection.banner) ?? .none
    }

    /// A storage problem of the account. A store that is only busy while the window shows the account's opening wait is
    /// part of that opening (a lock another process holds a few seconds at launch, retried at 2, 4 and 8 s): the opening
    /// line says Fabric is opening the account and continues by itself, not that it cannot write to its storage, which
    /// said a failing disk for a lock that clears in seconds (N28L-26); once the opening wait ends, the line shows.
    private static func storage(of problem: DeliveryProblem, opening: Bool) -> HealthBanner? {
        switch problem {
        case .storageUnavailable(.unavailable) where opening: nil
        case .storageUnavailable(let problem): .storage(.unavailable(problem))
        case .storeIntegrity(let problem): .storage(.integrity(problem))
        default: nil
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
    private static func delivery(of problem: DeliveryProblem) -> HealthBanner? {
        switch problem {
        case .storageUnavailable, .storeIntegrity, .ownershipUnavailable, .sealingKeyUnavailable: nil
        default: .delivery(problem)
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
    private static func ownership(of facts: BannerFacts) -> HealthBanner? {
        facts.problems.contains(.ownershipUnavailable) ? .ownershipBlocked : nil
    }

    /// The sealing-key banner, from the account's problems or the session's credential read.
    ///
    /// A session read of `interactionRequired` alone names no Keychain wait (`opening(of:)` says what it is). A Keychain
    /// that does need the person is reported by the custody check as the account's `sealingKeyUnavailable` problem, which
    /// still shows. Read alone, it showed "Waiting for the Keychain…" after every sign-in until the account was owned,
    /// while nothing waited for the Keychain.
    private static func sealingKey(of facts: BannerFacts) -> HealthBanner? {
        for problem in facts.problems {
            if case .sealingKeyUnavailable(let reason) = problem {
                return .sealingKeyWaiting(reason)
            }
        }
        if case .credentialsUnavailable(let reason) = facts.session, reason != .interactionRequired {
            return .sealingKeyWaiting(reason)
        }
        return nil
    }

    /// The opening line, while the window shows the account's opening wait (`BannerFacts.opening`) and no Keychain wait
    /// names a cause of its own.
    private static func opening(of facts: BannerFacts) -> HealthBanner? {
        facts.opening && sealingKey(of: facts) == nil ? .openingAccount : nil
    }

    /// Whether `session` is the account's opening wait: a session read of `interactionRequired` alone, which the
    /// credential store answers for an account whose store this process has not opened yet (a new account between
    /// sign-in and ownership) and the session for a token read racing a stage change; either way Fabric is opening the
    /// account. The window holds it (`OpeningWaitHold`) before it passes `BannerFacts.opening`.
    package static func waitsForOpening(_ session: SessionPresentation) -> Bool {
        session == .credentialsUnavailable(.interactionRequired)
    }

    /// The identity banner.
    private static func identity(of identity: OwnIdentityState) -> HealthBanner? {
        if case .identityChanged(let change) = identity { .identityChanged(change) } else { nil }
    }

    /// The encryption reminder the account calls for: Verify… while this Mac is unverified, Set Up Recovery… once it is
    /// verified and no recovery exists. None for a guest or before the security overview is read (`encryption` nil), none
    /// without an identity (the server or the account has no cross-signing yet), none while recovery's state is unknown.
    private static func encryptionSetup(of facts: BannerFacts) -> HealthBanner? {
        guard let setup = facts.encryption else {
            return nil
        }
        if setup.identitySetupWaitsForYou {
            return .identitySetupNeedsYou
        }
        switch facts.identity {
        case .thisDeviceUnverified: return .thisMacUnverified
        case .verified:
            switch setup.recovery {
            case .loaded(.notConfigured): return .recoveryNotSetUp
            case .loaded(.configured):
                if setup.recoveryKeyNotSaved {
                    return .recoveryKeyNotSaved
                }
                return setup.keys == .backupKeyNotHeld ? .backupKeyNotHere : nil
            case .notLoaded: return nil
            }
        case .loading, .noIdentity, .identityChanged: return nil
        }
    }

    /// How long Fabric is offline before the banner shows.
    package static let offlineGrace = Duration.seconds(3)

    /// Every fact the facts hold, each once, without the ranking `select` applies: every problem of the account, not
    /// only the one its delivery health shows.
    private static func all(_ facts: BannerFacts) -> [HealthBanner] {
        let storage = facts.problems.compactMap { storage(of: $0, opening: facts.opening) }
        let delivery = facts.problems.compactMap(delivery(of:))
        let others = [
            session(of: facts.session), offline(facts.connectivity, now: facts.now), ownership(of: facts), sealingKey(of: facts), opening(of: facts),
            identity(of: facts.identity), encryptionSetup(of: facts),
        ]
        return storage + delivery + others.compactMap { $0 } + facts.refusals.map(HealthBanner.changeNotSaved)
            + facts.forwardFailures.map(HealthBanner.forwardFailure)
    }

    /// The three tiers of the facts (DESIGN.md 3.20.1, 3.20.4; MAP §20): the highest-ranked tier-3 fact is the
    /// account's one card; every other tier-3 fact becomes a tier-2 line, then the tier-2 and tier-1 facts follow in
    /// MAP §20's order. Facts in `dismissed` no longer rank. A locked account has no card and no line: the window shows
    /// its locked state instead (3.20.6).
    package static func tiers(_ facts: BannerFacts, dismissed: [HealthBanner] = []) -> HealthTiers {
        let present = all(facts).filter { $0.tier != nil && !dismissed.contains($0) && !$0.repeats(facts) }
        let cards = present.filter { $0.tier == .card }.sorted { $0.rank < $1.rank }
        let lines = Array(cards.dropFirst()) + present.filter { $0.tier == .act }.sorted { $0.rank < $1.rank }
            + present.filter { $0.tier == .waiting }.sorted { $0.rank < $1.rank }
        return HealthTiers(card: cards.first, lines: lines, catchingUp: facts.catchingUp)
    }

    /// Whether the fact repeats another of `facts`: a soft logout's session and its delivery problem are one fact.
    private func repeats(_ facts: BannerFacts) -> Bool {
        if case .delivery(.sessionEnded) = self, case .softLoggedOut = facts.session {
            return true
        }
        return false
    }

    /// The name a closed encryption reminder is kept under across launches, until its state changes; nil for every
    /// other fact, whose close lasts the launch.
    package var rememberedName: String? {
        // This Mac unverified is not kept closed across launches: until it is verified, some people may not see what is
        // sent from it, so the person hears again at the next launch (the lead's decision of 2026-11-22).
        switch self {
        case .backupKeyNotHere: "backupKeyNotHere"
        default: nil
        }
    }

    /// The reminder kept under `name`, if one is.
    package static func remembered(named name: String) -> HealthBanner? {
        [HealthBanner.backupKeyNotHere].first { $0.rememberedName == name }
    }

    /// The fact's tier (MAP §20's table): nil for a state that is neither a card nor a line (the locked account, which
    /// is the window's locked state, and the session's own transitions).
    package var tier: HealthTier? {
        switch self {
        case .storage(.unavailable(.unavailable)): .waiting
        case .storage: .card
        case .session(.softLoggedOut), .session(.deviceRevoked), .session(.retired), .session(.unsupportedStage), .session(.restricted(.suspended)): .card
        case .session(.restricted(.locked)), .session(.active), .session(.credentialsUnavailable), .session(.signingOut), .session(.signingIn): nil
        case .delivery(.sessionEnded), .delivery(.resourceLimited): .card
        case .delivery(.agentOutdated): .waiting
        case .delivery: .act
        case .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount: .waiting
        case .identityChanged: .card
        case .thisMacUnverified, .recoveryNotSetUp, .recoveryKeyNotSaved, .backupKeyNotHere, .identitySetupNeedsYou, .changeNotSaved, .forwardFailure: .act
        }
    }

    /// The fact's place within its tier, lowest first: for cards 3.20.4's ranking (the health cards in `BannerContent`'s
    /// severity order, then the suspension, then the resource limit); for lines MAP §20's table order.
    package var rank: Int {
        switch self {
        case .storage(.unavailable(.unavailable)): 20
        case .storage: 0
        case .session(.restricted(.suspended)): 40
        case .session: 10
        case .delivery(.resourceLimited): 50
        case .delivery(.sessionEnded): 20
        // An optional permission comes after the encryption reminders: a missing recovery can lose messages for good, and
        // in a short window the foot shows one row (C-357 A57).
        case .delivery(.notificationsNotAuthorized): 95
        case .delivery(let problem): problem.rank
        case .identityChanged: 30
        case .identitySetupNeedsYou: 89
        case .thisMacUnverified: 90
        case .recoveryNotSetUp, .recoveryKeyNotSaved: 91
        case .backupKeyNotHere: 92
        case .changeNotSaved: 93
        case .forwardFailure: 94
        case .offline: 0
        case .ownershipBlocked: 3
        case .sealingKeyWaiting: 4
        case .openingAccount: 5
        }
    }
}

/// The three tiers of trouble (DESIGN.md 3.20.1).
nonisolated package enum HealthTier: Sendable, Equatable {
    /// Tier 1: Fabric waits; nothing to do. A footer line.
    case waiting
    /// Tier 2: the user should act; nothing is lost. A footer line with its button.
    case act
    /// Tier 3: the account cannot work without the user. The card under the conversation header.
    case card
}

/// The account's trouble as the window draws it: one card, then the footer's lines (highest on top) and the catch-up's
/// progress, which is a tier-1 line of its own (R2-PERFORMANCE-12).
nonisolated package struct HealthTiers: Sendable, Equatable {
    /// The one tier-3 card, if any.
    package let card: HealthBanner?
    /// The lines, highest-ranked first: lower-ranked tier-3 facts, then tier 2, then tier 1.
    package let lines: [HealthBanner]
    /// The catch-up's progress while the account catches up.
    package let catchingUp: CatchUpProgress?

    /// Tiers of their parts.
    package init(card: HealthBanner?, lines: [HealthBanner], catchingUp: CatchUpProgress?) {
        self.card = card
        self.lines = lines
        self.catchingUp = catchingUp
    }

    /// Nothing to show.
    package static let none = HealthTiers(card: nil, lines: [], catchingUp: nil)
}

/// Everything the banner is chosen from.
nonisolated package struct BannerFacts: Sendable, Equatable {
    /// The account's session state.
    package let session: SessionPresentation
    /// PN's delivery health of the account (agent problems included): its most important problem, else its catch-up.
    package let delivery: DeliveryHealth
    /// Every delivery problem of the account, the most important first: the one `delivery` shows and the ones it hides,
    /// which the tiers rank all together (3.20.4).
    package let problems: [DeliveryProblem]
    /// The catch-up's progress, a tier-1 line whatever problems hold beside it.
    package let catchingUp: CatchUpProgress?
    /// The network path.
    package let connectivity: ConnectivityFact
    /// The account's identity state.
    package let identity: OwnIdentityState
    /// What the encryption reminders read; nil for a guest or before the security overview is read.
    package let encryption: EncryptionSetup?
    /// Whether the window shows the account's opening wait: `HealthBanner.waitsForOpening` of the session, held a
    /// second before it shows and a second once shown (`OpeningWaitHold`).
    package let opening: Bool
    /// Now, on the clock `connectivity` was observed on.
    package let now: ContinuousClock.Instant
    /// The changes of the person's settings the server refused while no pane followed them, oldest first.
    package let refusals: [RefusedChange]
    /// The closed-source forwards whose outcomes are still shown in this account.
    package let forwardFailures: [ForwardFailureNotice]

    /// Facts from their parts. `problems` defaults to the one problem `delivery` shows and `catchingUp` to its catch-up;
    /// the window passes every problem and the catch-up the health board holds, and whether it shows the opening wait
    /// (none unless it says so).
    package init(
        session: SessionPresentation, delivery: DeliveryHealth, connectivity: ConnectivityFact, identity: OwnIdentityState,
        now: ContinuousClock.Instant, problems: [DeliveryProblem]? = nil, catchingUp: CatchUpProgress? = nil, encryption: EncryptionSetup? = nil,
        opening: Bool = false, refusals: [RefusedChange] = [], forwardFailures: [ForwardFailureNotice] = []
    ) {
        self.refusals = refusals
        self.forwardFailures = forwardFailures
        self.opening = opening
        self.encryption = encryption
        self.session = session
        self.delivery = delivery
        let shown: [DeliveryProblem] = if case .degraded(let problem) = delivery { [problem] } else { [] }
        let all = (problems ?? []) + shown.filter { !(problems ?? []).contains($0) }
        self.problems = all.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
        let delivered: CatchUpProgress? = if case .catchingUp(let progress) = delivery { progress } else { nil }
        self.catchingUp = catchingUp ?? delivered
        self.connectivity = connectivity
        self.identity = identity
        self.now = now
    }

    /// The same facts `elapsed` later.
    package func advanced(by elapsed: Duration) -> BannerFacts {
        BannerFacts(
            session: session, delivery: delivery, connectivity: connectivity, identity: identity, now: now.advanced(by: elapsed), problems: problems,
            catchingUp: catchingUp, encryption: encryption, opening: opening, refusals: refusals, forwardFailures: forwardFailures)
    }
}

/// The locally displayed failure and its available remedy, with routing kept in the account session.
nonisolated package struct ForwardFailureNotice: Sendable, Equatable {
    /// The operation that can be dismissed or retried.
    package let id: UUID
    /// The failure and the selected destination, if one was chosen.
    package let text: String
    /// Whether an explicit retry can use the existing forward route.
    package let offersRetry: Bool

    /// Supplies the resolved feedback to the account notice surface.
    package init(id: UUID, text: String, offersRetry: Bool) {
        self.id = id
        self.text = text
        self.offersRetry = offersRetry
    }
}

/// A change of the person's settings the server refused (DC 13.2): which setting, and why, as the line says it.
nonisolated package struct RefusedChange: Sendable, Equatable {
    /// The setting.
    package let setting: RefusedSetting
    /// Why it was refused.
    package let reason: RefusalReason

    /// A refusal of its parts.
    package init(setting: RefusedSetting, reason: RefusalReason) {
        self.setting = setting
        self.reason = reason
    }

    /// The refusal of `edit`.
    package init(_ edit: RefusedDocumentEdit) {
        self.init(setting: edit.setting, reason: RefusalReason(edit.reason))
    }
}

/// Why the server refused a change, as the person is told.
nonisolated package enum RefusalReason: Sendable, Equatable {
    /// The server does not allow it (`M_FORBIDDEN`, or a server that does not let the account write it).
    case notAllowed
    /// Another device changed the setting at the same moment, or changed it so this change no longer applies.
    case changedElsewhere
    /// The server refused with this error code.
    case code(String)
    /// Fabric tried until its limit without an answer it could use.
    case gaveUp
    /// A reason this build cannot read.
    case unknown

    /// The reason the intent kept.
    package init(_ reason: TerminalReason?) {
        switch reason {
        case .rejected(let code)?: self = code.rawValue == "M_FORBIDDEN" ? .notAllowed : .code(code.rawValue)
        case .notPermittedByServer?: self = .notAllowed
        case .concurrentEditing?, .preconditionFailed?: self = .changedElsewhere
        case .gaveUp?, .notConfirmed?: self = .gaveUp
        case .cancelled?, .localFault?, nil: self = .unknown
        }
    }
}

/// What the encryption reminders read of a full account whose security overview was read.
nonisolated package struct EncryptionSetup: Sendable, Equatable {
    /// Whether recovery (secret storage with a default key) is set up.
    package let recovery: SecretStorageState
    /// Whether recovery is set up with the key this Mac made and the person has not confirmed they saved it.
    package let recoveryKeyNotSaved: Bool
    /// The key storage's verdict on this Mac's keys (EI 1.26): `backupKeyNotHeld` when this Mac lacks the backup's key.
    package let keys: CryptoConfigurationVerdict
    /// Whether the identity's setup waits for the person's password or single sign-on, which Fabric can answer
    /// (`IdentityPublishing.waitingForYou(answerable: true)`).
    package let identitySetupWaitsForYou: Bool

    /// The facts from their parts.
    package init(
        recovery: SecretStorageState, recoveryKeyNotSaved: Bool = false, keys: CryptoConfigurationVerdict = .loading, identitySetupWaitsForYou: Bool = false
    ) {
        self.recovery = recovery
        self.recoveryKeyNotSaved = recoveryKeyNotSaved
        self.keys = keys
        self.identitySetupWaitsForYou = identitySetupWaitsForYou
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
    /// Repeats the failed preparation of one forward in this account.
    case retryForward(UUID)
}

/// The banner chosen, or none.
nonisolated package enum BannerSelection: Sendable, Equatable {
    /// Nothing is wrong enough to show.
    case none
    /// This banner.
    case banner(HealthBanner)
}

/// Whether the facts read the account's encryption state.
extension BannerFacts {
    /// Whether the account's encryption state is read: the security overview of a full account, and an identity that is
    /// no longer loading. Only then does a missing encryption reminder mean its state changed.
    package var encryptionSettled: Bool {
        guard encryption != nil else {
            return false
        }
        if case .loading = identity {
            return false
        }
        return true
    }
}
