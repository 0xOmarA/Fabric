package import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricJSON
internal import FabricProtocol
internal import FabricSync
internal import Observation

/// The security pane and the identity banner (ES 1.8.11; EI 5.2 "UI models"): this device's identity state as EI's
/// trust graph evaluates it, whether secret storage exists, the account's key storage as the configuration verdict judges
/// it, and the open verification flows, read in one snapshot and rebuilt on trust, backup and account-data commits (a
/// stored Megolm session counts as a backup commit: it changes how many keys are left to back up).
///
/// Nothing here decides trust: `TrustReader`, `CryptoConfigurationVerdict` and `VerificationFlowReader` answer, and the
/// model only shows their answers. Secret storage counts as configured when the default-key pointer names a key whose
/// description is stored; before the first sync batch it is `notLoaded`, so no prompt appears while data is missing
/// (EI 1.28). Whether recovery is fully set up is the verdict's to say (EI 1.26: "the UI's key storage state and every
/// repair action come from this verdict"): a pointer whose key holds neither the cross-signing keys nor the backup key
/// is configured secret storage that needs a repair, never "set up".
///
/// ```swift
/// let security = SecurityModel(device: own, reader: pool, feed: feed, scheduler: scheduler, time: environment.time)
/// if case .loaded(let overview) = security.content, case .identityChanged = overview.identity { showBanner() }
/// ```
package final class SecurityModel: Observable {
    /// The live query.
    private let query: LiveQuery<SecurityDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// What the pane shows.
    private var storedContent = SecurityContent.loading
    /// Measures how long an identity has been publishing (`IdentityOperations.publishingWait`).
    private let clock: OpenedClock
    /// The activity the bound's task is counted in.
    private let activity: Activity
    /// The bound's task, while one runs.
    private let bound = ModelTasks()
    /// Whether the bound runs for the publishing the overview shows.
    private var boundRunning = false
    /// Whether the publishing shown went on past its bound; cleared when no identity is publishing.
    private var overdue = false

    /// The security overview of `device`'s account; how long an identity has been publishing is measured on `time`.
    package init(device: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, time: TimeSource) {
        clock = .continuous(of: time)
        activity = time.activity
        query = LiveQuery(
            definition: SecurityDefinition(device: device), parameters: SecurityParameters(), reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// What the pane shows.
    package var content: SecurityContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Reads the overview again (Try Again after a failed read).
    package func reread() {
        query.refresh()
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<SecurityOverview>) {
        let next: SecurityContent =
            switch (application, storedContent) {
            case (.output(let overview, _), _): .loaded(bounded(overview))
            case (.failure(let failure), .loaded(let overview)), (.failure(let failure), .failedKeeping(let overview, _)):
                .failedKeeping(overview, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
    }

    /// `overview` as the pane shows it: an identity publishing for longer than `IdentityOperations.publishingWait`
    /// counts as `overdue`. The bound starts at the first overview that reads it publishing and ends with the first that
    /// does not; the same journal read decides both, as it decides Create Identity's wait.
    private func bounded(_ overview: SecurityOverview) -> SecurityOverview {
        guard overview.identityPublishing == .publishing else {
            bound.cancelAll()
            boundRunning = false
            overdue = false
            return overview
        }
        if overdue {
            return overview.publishing(.overdue)
        }
        if !boundRunning {
            boundRunning = true
            let clock = clock
            bound.spawn(tracked: activity, "security.identityPublishingBound") { [weak self] in
                do throws(CancellationError) {
                    try await clock.sleep(for: IdentityOperations.publishingWait)
                } catch {
                    return
                }
                self?.passedBound()
            }
        }
        return overview
    }

    /// The bound passed while the overview still reads an identity publishing: it shows `overdue` from now on, until no
    /// identity is publishing.
    private func passedBound() {
        boundRunning = false
        overdue = true
        let next: SecurityContent
        switch storedContent {
        case .loaded(let shown) where shown.identityPublishing == .publishing:
            next = .loaded(shown.publishing(.overdue))
        case .failedKeeping(let shown, let failure) where shown.identityPublishing == .publishing:
            next = .failedKeeping(shown.publishing(.overdue), failure)
        case .loading, .loaded, .failedKeeping, .failed:
            return
        }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
    }
}

/// The security overview's live query.
nonisolated package struct SecurityDefinition: LiveQueryDefinition {
    /// This device.
    package let device: OwnDevice

    /// A definition for `device`.
    package init(device: OwnDevice) {
        self.device = device
    }

    /// Trust and verification, backup and secret storage, the account data the pointers live in, and the account's own
    /// work (an identity operation parking to wait for the person, `IdentityPublishing.waitingForYou`).
    package var interest: Set<InputKind> {
        [.trust, .keyBackup, .accountData, .outgoing]
    }

    /// Any change of trust, backup or account data concerns the overview; of the work, only the account's own lanes
    /// (where identity operations run), never a room's sends.
    package func touches(_ changes: DirtySet, parameters: SecurityParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: [.trust, .keyBackup, .accountData]) || ChangeMatch.touchesAccount(changes, kinds: [.outgoing])
    }

    /// The identity state, the recovery state, the key-storage verdict and the flows, in one snapshot.
    package func read(_ parameters: SecurityParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SecurityOverview {
        let recovery = try Self.secretStorage(in: snapshot)
        let load: SecretStorageLoad =
            switch recovery {
            case .notLoaded: .notLoaded
            case .loaded: .loaded
            }
        let configuration = try AccountCryptoConfiguration.read(for: device, secretStorage: load, in: snapshot)
        let backup = try BackupStateStore.current(in: snapshot)
        let running = KeyBackupActivity(backup, pendingUploads: 0)
        let activity: KeyBackupActivity =
            switch running {
            case .notBackingUp: .notBackingUp
            case .upToDate, .backingUp:
                KeyBackupActivity(backup, pendingUploads: Int(try BackupEligibility.count(generation: backup.generation, in: snapshot)))
            }
        let choice = KeyBackupChoice(backup.preference, disabledBy: try backupWriter(in: snapshot))
        return SecurityOverview(
            identity: try TrustReader(device: device).ownIdentity(secretStorage: recovery, in: snapshot), recovery: recovery,
            keyStorage: CryptoConfigurationVerdict.judge(configuration), flows: try VerificationFlowReader(device: device).flows(in: snapshot),
            backup: KeyBackupFacts(choice: choice, activity: activity), verifiers: try TrustGraph.verifiers(of: device, in: snapshot),
            serverBackup: ServerKeyBackup(configuration.backup), recoveryKeyNotSaved: try IdentityOperations.keptRecoveryKey(in: snapshot) != .none,
            recoveryReadiness: try SecretStorageReadiness.of(device, in: snapshot),
            identityPublishing: try Self.publishing(in: snapshot),
            backupKeyInDefaultStorage: Self.backupKeyInDefaultStorage(configuration.secretStorage))
    }

    /// Whether the default recovery key has an encrypted backup key copy to try.
    private static func backupKeyInDefaultStorage(_ contents: SecretStorageContents) -> Bool {
        guard case .key(let key) = contents.defaultKey, case .described = contents.descriptions[key],
            case .copy = contents.entries(of: .megolmBackupV1).entries[key]
        else {
            return false
        }
        return true
    }

    /// Where this Mac's publishing of an identity stands: waiting for the person's authentication, under way, or none.
    private static func publishing(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IdentityPublishing {
        if let waiting = try IdentityOperations.identityWaitingForAuthentication(in: snapshot) {
            return .waitingForYou(answerable: waiting.answerable)
        }
        return try IdentityOperations.identityBeingPublished(in: snapshot) ? .publishing : .none
    }

    /// Who turned key backup off, as the synced `m.key_backup` says: another device when it reads `enabled: false`
    /// without this device's mark (`KeyBackupWriterMark`, which Fabric writes beside its own `enabled: false`); this Mac
    /// otherwise, including while this Mac's own write has not come back with a sync batch yet.
    private func backupWriter(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KeyBackupWriter {
        guard let content = try snapshot.query(GlobalAccountDataQuery.ofType, SecretStorageDocument.keyBackup.eventType).first,
            let document = try? JSONDocument.parse(content), let object = try? JSONObject(json: document.root), object["enabled"] == .bool(false)
        else {
            return .thisMac
        }
        return KeyBackupWriterMark.isMarked(object, by: device.device) ? .thisMac : .anotherDevice
    }

    /// The overview as read; there is nothing to diff.
    package func build(_ page: SecurityOverview, parameters: SecurityParameters, prior: Prior<SecurityOverview>) -> SecurityOverview {
        page
    }

    /// Whether secret storage is configured: `notLoaded` until the skeleton committed and the stream carries a token
    /// (account data arrives with it), `configured` when the default-key pointer names a stored key description.
    private static func secretStorage(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SecretStorageState {
        guard case .stored(let position) = try snapshot.streamPosition(), case .streaming = position.phase else {
            return .notLoaded
        }
        guard let pointer = try snapshot.query(GlobalAccountDataQuery.ofType, "m.secret_storage.default_key").first,
            let document = try? JSONDocument.parse(pointer), let content = try? DefaultKeyContent(json: document.root),
            try snapshot.query(GlobalAccountDataQuery.ofType, "m.secret_storage.key." + content.key).first != nil
        else {
            return .loaded(.notConfigured)
        }
        return .loaded(.configured)
    }
}

/// The overview takes no parameters.
nonisolated package struct SecurityParameters: Sendable, Equatable {
    /// The only parameters.
    package init() {}
}

/// What the security pane shows.
nonisolated package struct SecurityOverview: Sendable, Equatable {
    /// This device's identity state (EI 1.23).
    package let identity: OwnIdentityState
    /// Whether secret storage exists: the default key names a stored description (the input of the identity state and of
    /// the pane's set-up or change buttons). It says nothing about what the storage holds; `keyStorage` does.
    package let recovery: SecretStorageState
    /// The account's key storage as the configuration verdict judges it (EI 1.26), with its one repair (`repair`), which
    /// the pane offers as a security action (`SecurityRepairOffer`).
    package let keyStorage: CryptoConfigurationVerdict
    /// The open and recent verification flows.
    package let flows: [FlowSummary]
    /// The stored backup choice and what the backup does now, which the Key backup row shows (3.14.12).
    package let backup: KeyBackupFacts
    /// The account's other devices that can verify this one (`startVerification(.ownDevices)` asks them), whatever
    /// this Mac's state: the Recovery row offers Verify This Mac… only when one exists.
    package let verifiers: [DeviceId]
    /// Whether the server holds a key backup, as last read. The verdict judges a backup only when one exists, so a
    /// `consistent` verdict says nothing about whether keys are backed up; this does.
    package let serverBackup: ServerKeyBackup
    /// Whether this Mac keeps the recovery key it made for the current default key because the person has not confirmed
    /// they saved it (`IdentityOperations.keptRecoveryKey`): recovery is set up, but until then the reminders go on and
    /// the Recovery row offers the key again.
    package let recoveryKeyNotSaved: Bool
    /// Whether this Mac can write recovery now (`SecretStorageReadiness`): `identityNotHeld` when the account's identity
    /// is published by another device and this Mac does not hold it, where Set Up Recovery could only fail until this
    /// Mac is verified.
    package let recoveryReadiness: SecretStorageReadiness
    /// Whether this Mac is publishing an identity it has not confirmed yet (`IdentityOperations.identityBeingPublished`,
    /// the read that makes Create Identity wait), and whether that has gone on past its bound (`SecurityModel`).
    package let identityPublishing: IdentityPublishing
    /// The default recovery key has a well-formed encrypted backup-key copy. The entered key still has to open it.
    package let backupKeyInDefaultStorage: Bool

    /// An overview from its parts.
    package init(
        identity: OwnIdentityState, recovery: SecretStorageState, keyStorage: CryptoConfigurationVerdict, flows: [FlowSummary],
        backup: KeyBackupFacts = KeyBackupFacts(choice: .unset, activity: .notBackingUp), verifiers: [DeviceId] = [],
        serverBackup: ServerKeyBackup = .notRead, recoveryKeyNotSaved: Bool = false, recoveryReadiness: SecretStorageReadiness = .ready,
        identityPublishing: IdentityPublishing = .none, backupKeyInDefaultStorage: Bool = false
    ) {
        self.backupKeyInDefaultStorage = backupKeyInDefaultStorage
        self.identityPublishing = identityPublishing
        self.recoveryReadiness = recoveryReadiness
        self.recoveryKeyNotSaved = recoveryKeyNotSaved
        self.identity = identity
        self.recovery = recovery
        self.keyStorage = keyStorage
        self.flows = flows
        self.backup = backup
        self.verifiers = verifiers
        self.serverBackup = serverBackup
    }

    /// The same overview with `publishing` in place of its identity publishing.
    package func publishing(_ publishing: IdentityPublishing) -> SecurityOverview {
        SecurityOverview(
            identity: identity, recovery: recovery, keyStorage: keyStorage, flows: flows, backup: backup, verifiers: verifiers, serverBackup: serverBackup,
            recoveryKeyNotSaved: recoveryKeyNotSaved, recoveryReadiness: recoveryReadiness, identityPublishing: publishing)
    }

    /// Whether recovery is fully set up: the verdict finds nothing to repair (`consistent`, or backup turned off by the
    /// user). Only then may the pane say so.
    package var isRecoveryFullySetUp: Bool {
        switch keyStorage {
        case .consistent, .backupDisabledByPreference: true
        case .loading, .noSecretStorage, .secretEncryptedWithNonDefaultKey, .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage,
            .backupKeyMismatchesBackupVersion, .backupKeyNotHeld, .publicKeysNotPublished, .privateKeysMismatchPublished, .secretAlsoEncryptedUnderOtherKeys,
            .backupUntrusted:
            false
        }
    }
}

/// Where this Mac's publishing of a new cross-signing identity stands (row K11): the silent bootstrap after sign-in, or a
/// reset, has uploaded or is about to upload an identity it has not confirmed yet.
nonisolated package enum IdentityPublishing: Sendable, Equatable {
    /// Nothing is being published.
    case none
    /// An identity is being published, for less than `IdentityOperations.publishingWait` so far: Settings says it is being
    /// set up and offers nothing that would wait for it.
    case publishing
    /// An identity has been publishing for longer than `IdentityOperations.publishingWait`: Settings shows the identity's
    /// state as it reads, and an action pressed then waits and gives up as it does on its own.
    case overdue
    /// The identity's setup waits for the person: the server asked for a password or a single sign-on before its first
    /// upload, and nothing goes on until someone answers. `answerable` says whether Fabric can answer what the server
    /// asks for, so the window offers its Continue button only then.
    case waitingForYou(answerable: Bool)
}

/// Whether the account's server holds a key backup (`GET /room_keys/version`), as last read.
nonisolated package enum ServerKeyBackup: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// The server has no backup.
    case absent
    /// The server has a current backup version.
    case present

    /// The presence of the configuration's backup.
    package init(_ backup: BackupConfiguration) {
        switch backup {
        case .notRead: self = .notRead
        case .absent: self = .absent
        case .version, .unusable: self = .present
        }
    }
}

/// The account's key backup as the Key backup row reads it: the stored `m.key_backup` choice with who turned it off,
/// and what Fabric's backup does now (DESIGN.md 3.14.12).
nonisolated package struct KeyBackupFacts: Sendable, Equatable {
    /// The stored choice.
    package let choice: KeyBackupChoice
    /// What the backup does.
    package let activity: KeyBackupActivity

    /// The facts from their parts.
    package init(choice: KeyBackupChoice, activity: KeyBackupActivity) {
        self.choice = choice
        self.activity = activity
    }
}

/// What the security pane shows.
package enum SecurityContent {
    /// The first read has not finished.
    case loading
    /// The overview.
    case loaded(SecurityOverview)
    /// The last read failed; the overview before stays shown.
    case failedKeeping(SecurityOverview, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}

/// One global account-data document's content by type (`account_data` primary key).
nonisolated enum GlobalAccountDataQuery: StoreQuery {
    /// By type.
    case ofType

    /// The type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per security-pane update.
    var heat: StatementHeat { .ordinary }
}
