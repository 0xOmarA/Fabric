package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricRichText
package import FabricStore
package import FabricSync
package import FabricWork
internal import Foundation

/// Everything one account's runtime is composed from that does not depend on a lease (backbone 10.3): the
/// account and its device, the role of this process, the account's sender and homeserver clocks, its store and
/// sealing key, and the values the UI supplies (preview vocabulary, the temporary folder of decrypt-for-upload, the
/// upload limit, key-file transfers).
///
/// ```swift
/// let context = AccountContext(account: registered, role: .app, environment: environment)
/// ```
package struct AccountContext: Sendable {
    /// The registry row, as read under the lock of the lease the context serves (PN 1.3.2).
    package private(set) var account: RegisteredAccount
    /// This device.
    package let own: OwnDevice
    /// The role this process runs.
    package let role: RuntimeRole
    /// The account's store.
    package let store: StoreLocation
    /// The account's sealing key as the store codec reads it.
    package let sealing: any SealingKeyProvider
    /// The coordinator, feeding the account's homeserver clocks and restriction watch.
    package let sender: AccountSender
    /// Whether the server restricts the account, learned from its requests (CR-W0-17); one per context, so it
    /// outlives each lease.
    package let restrictions: AccountRestrictionWatch
    /// Whether the server holds the account to a resource limit, learned from its requests (CR-W6-16); one per context,
    /// so it outlives each lease.
    package let limits: ResourceLimitWatch
    /// Uploads and downloads, reporting to the restriction watch as `sender` does.
    package let transfers: any TransferSender
    /// The coordinator's received byte counts, for the watchdog and the sync engine.
    package let bytes: any ResponseByteSource
    /// EI's homeserver clock of the account.
    package let homeserverClock: ObservedHomeserverClock
    /// The token refresher's estimate of the same clock.
    package let estimate: ServerClockEstimate
    /// The words previews insert for spoilers and structure (localised by the composition root).
    package let vocabulary: ProjectionVocabulary
    /// Where decrypt-for-upload writes temporary plaintext.
    package let temporary: TemporaryPlaintextRoot
    /// The homeserver's upload limit: the account's stored server facts, read inside each send's transaction (R031).
    package let uploadLimit: any UploadLimitSource
    /// Key exports the UI asked for.
    package let exports: KeyTransfers<KeyExportRequest, KeyExportOutcome>
    /// Key imports the UI asked for.
    package let imports: KeyTransfers<KeyImportRequest, KeyImportOutcome>
    /// What the account operations' answers leave for the settings' runs (an identity server's unbind result).
    package let receipts: OperationReceipts
    /// Which release's kinds and handlers the owner registers (`current` outside `FabricHost`).
    package let registrations: RegistrationRelease
    /// The data migrations the owner registers as jobs (`current` outside suite bundles and tests).
    package let migrations: DataMigrationSet
    /// Sessions per `e2ee.salvageRetired` transaction (EI 1.11): the environment's, production's unless a test chose.
    package let salvageChunk: SalvageChunkSize
    /// How the owner posts the ledger's notices (agent access 2.4): the coordinator's plan at the acquisition.
    package private(set) var posting = PostingProfile.standard
    /// Agent access's arrival journal of the account (agent access 8.2): written by the ledger's pass, EI's to-device
    /// ingest and its own projection while its switch says the account has a grant, which the owner reads through
    /// `AgentGrantPresence` (no grant store before agent access's grants exist, so it starts off).
    package let arrivals: ArrivalJournal

    /// The context of `account` in a process of `role`, whose restriction watch starts from the registry's `lock`.
    package init(account: RegisteredAccount, role: RuntimeRole, environment: RuntimeEnvironment, lock: StoredLock = .unlocked) {
        self.account = account
        own = OwnDevice(user: account.userId, device: account.deviceId, account: account.key)
        self.role = role
        store = StoreLocation(root: environment.paths, account: account.key)
        sealing = environment.custodian.sealingKey(for: account.key)
        let clock = ObservedHomeserverClock(continuous: environment.time.continuous)
        let estimate = ServerClockEstimate(time: environment.time)
        environment.serverClocks.register(estimate, for: account.key)
        homeserverClock = clock
        arrivals = ArrivalJournal(recording: ArrivalRecording(.off), clock: clock)
        self.estimate = estimate
        let restrictions = AccountRestrictionWatch(account: account.key, reports: environment.restrictions, stored: lock)
        self.restrictions = restrictions
        let limits = ResourceLimitWatch(account: account.key)
        self.limits = limits
        sender = AccountSender(base: environment.network.sender, clock: clock, estimate: estimate, restrictions: restrictions, limits: limits)
        transfers = AccountTransfers(base: environment.network.transfers, restrictions: restrictions, limits: limits)
        bytes = environment.network.bytes
        vocabulary = environment.vocabulary
        temporary = environment.temporary
        uploadLimit = StoredUploadLimit()
        exports = KeyTransfers()
        imports = KeyTransfers()
        receipts = OperationReceipts()
        registrations = environment.registrations
        migrations = environment.migrations
        salvageChunk = environment.salvageChunk
    }

    /// The account's key.
    package var key: AccountKey {
        account.key
    }

    /// The account's user.
    package var user: UserId {
        account.userId
    }

    /// The same context for `row`, the account's row read again under the lock: its access decides the owner's profile
    /// (PN 1.3.7); every other part is kept, so channels the UI holds (key transfers) stay the same.
    package func reading(_ row: RegisteredAccount) -> AccountContext {
        var copy = self
        copy.account = row
        return copy
    }

    /// The same context for `row` read under the lock, composed to post with `posting` (agent access 2.4): the
    /// coordinator's plan at the acquisition decides it.
    package func reading(_ row: RegisteredAccount, posting: PostingProfile) -> AccountContext {
        var copy = reading(row)
        copy.posting = posting
        return copy
    }

    /// Which work the owner composes, from the row's access read under the lock (PN 1.3.7).
    package var access: AccessProfile {
        AccessProfile(account.access)
    }
}

/// The role this process runs, and how it holds locks (backbone 1.4.1, 3.2): the app role, the headless agent
/// role, or the test host in either behaviour (its holder records say `host`).
package enum RuntimeRole: Sendable, Equatable {
    /// The app role of the bundled executable.
    case app
    /// The headless agent role of the bundled executable.
    case agent
    /// `FabricHost`, behaving as the app or the agent, its stores making `syncs` (`StoreSyncs`: the declared syncs unless
    /// its rig launched it with `--store-syncs skipped`). The bundled roles have no such choice: their stores make the
    /// syncs each file declares.
    case host(RoleBehaviour, syncs: StoreSyncs = .declared)

    /// How the role behaves: priority, attention, presence, drain policy.
    package var behaviour: RoleBehaviour {
        switch self {
        case .app: .app
        case .agent: .agent
        case .host(let behaviour, _): behaviour
        }
    }

    /// Whether the role's stores make their files' syncs: always for the bundled roles, as launched for the test host.
    package var storeSyncs: StoreSyncs {
        switch self {
        case .app, .agent: .declared
        case .host(_, let syncs): syncs
        }
    }

    /// The role written into holder records and `ownership.holder_role`.
    package var processRole: ProcessRole {
        switch self {
        case .app: .app
        case .agent: .agent
        case .host: .host
        }
    }

    /// The process a notification log line names as the poster (`NotificationLog`): the app or the agent, as the role
    /// behaves, the test host included.
    package var posterRole: ProcessRole {
        switch behaviour {
        case .app: .app
        case .agent: .agent
        }
    }

    /// The sync engine's role: its live filter and `set_presence`.
    package var syncRole: SyncRole {
        switch behaviour {
        case .app: .app
        case .agent: .agent
        }
    }

    /// The deferred-job drain's role.
    package var drainRole: DrainRole {
        switch behaviour {
        case .app: .app
        case .agent: .agent
        }
    }

    /// The sizes of the role's store connections (DC 2.1) and their syncs. The test host behaving as the agent opens
    /// its stores with the agent's sizes, so the agent's footprint budget measured on it (backbone 9.1, BB-A22, PN-S28c)
    /// is measured with the agent's page caches and its one reader, not the host's larger ones; its stores make the
    /// syncs it was launched with.
    package var connectionProfile: ConnectionProfile {
        switch self {
        case .app: .app
        case .agent: .agent
        case .host(.agent, let syncs): ConnectionProfile.agent.making(syncs)
        case .host(.app, let syncs): ConnectionProfile.host.making(syncs)
        }
    }

    /// The number of reader connections per store (DC 2.1), by the same rule as `connectionProfile`.
    package var readerCount: ReaderCount {
        switch self {
        case .app: .forRole(.app)
        case .agent, .host(.agent, _): .forRole(.agent)
        case .host(.app, _): .forRole(.host)
        }
    }
}

/// The behaviour of a role (PN 1.2.5: the only role-specific behaviour is priority, attention source, presence
/// and response routing).
package enum RoleBehaviour: Sendable, Equatable {
    /// The UI role: owns every account while it runs, publishes attention, `online` presence, drains `appOnly`
    /// jobs.
    case app
    /// The headless role: owns only while no app holds `app.lock`, no attention, `offline` presence, `anyOwner`
    /// jobs only.
    case agent
}
