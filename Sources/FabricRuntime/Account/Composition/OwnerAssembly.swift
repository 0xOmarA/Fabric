internal import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
internal import FabricNotify
internal import FabricSearch
package import FabricStore
package import FabricSync
package import FabricWork
internal import Foundation

/// The intent kinds, command handlers, deferred jobs and crypto services of one lease (backbone 10.3, 4.7; EI 1.34;
/// DC 5.5): everything that needs the owner's writer, readers and change feed, registered in one place.
///
/// Kinds and services create intents through an `IntentCreator`, which only creates kinds its registry holds; a
/// kind's constructor takes such a creator, so the registry is assembled twice: a first pass registers every kind
/// over an empty creator to obtain the complete registry, and the second pass builds every kind and service with a
/// creator over that complete registry. Every lane check of backbone 4.3 (lint L13) runs at registration, in both
/// passes, so a kind that may park on the user in an automatic lane fails the composition.
///
/// The kinds and handlers are those of the context's `RegistrationRelease`: this build's, except in a `FabricHost` that
/// stands in for the next release (BB-A30).
///
/// The jobs are registered with their drain policies in both roles; the drain admits `appOnly` jobs only in the app
/// (backbone 10.3), so the agent stays light.
///
/// ```swift
/// let assembly = try OwnerAssembly(context: context, backfills: modules.backfills, lease: parts)
/// let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: assembly.kinds, conditions: conditions)
/// ```
package struct OwnerAssembly: Sendable {
    /// Every intent kind.
    package let kinds: IntentKindRegistry
    /// Every command handler.
    package let handlers: CommandHandlerRegistry
    /// Every deferred job.
    package let jobs: DeferredJobRegistry
    /// The crypto services over the complete registry.
    package let services: CryptoServices
    /// The account's identity server session (EI 1.37), over the complete registry's shared-document edits.
    package let identity: IdentitySession
    /// DC's send context of the lease, the one its send kinds and handlers share: decrypt-for-upload counts its chunks
    /// and its open file in the context's census, the process's (backbone 6.4), which a composition test reads here.
    let send: SendContext

    /// The assembly of one lease.
    package init(
        context: AccountContext, backfills: [any DataMigration], lease: LeaseParts
    ) throws(CompositionFailure) {
        let empty = IntentKindRegistry()
        let first = try Self.services(context: context, lease: lease, kinds: empty)
        let firstIdentity = Self.identity(context: context, lease: lease, kinds: empty)
        let complete = try Self.kinds(
            context: context, lease: lease, services: first, registry: empty, identity: firstIdentity,
            send: Self.sendContext(context: context, lease: lease, services: first, identity: firstIdentity))
        let creator = IntentCreator(kinds: complete)
        let services = try Self.services(context: context, lease: lease, kinds: complete)
        let identity = Self.identity(context: context, lease: lease, kinds: complete)
        let send = Self.sendContext(context: context, lease: lease, services: services, identity: identity)
        kinds = try Self.kinds(context: context, lease: lease, services: services, registry: complete, identity: identity, send: send)
        self.services = services
        self.identity = identity
        self.send = send
        handlers = try Self.handlers(context: context, lease: lease, kinds: kinds, services: services, identity: identity, send: send)
        jobs = try Self.jobs(
            context: context, lease: lease, kinds: kinds, services: services, creator: creator,
            backfills: backfills)
    }

    /// EI's services creating and reopening intents of `kinds`; verification with another user goes through
    /// DC's send pipeline (`VerificationRoomSends`, EI 1.24).
    private static func services(context: AccountContext, lease: LeaseParts, kinds: IntentKindRegistry) throws(CompositionFailure) -> CryptoServices {
        let creator = IntentCreator(kinds: kinds)
        let facts = DataCoreRoomFacts(account: context.user)
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: context.user), relevance: LedgerRelevance(),
            backup: context.access.backupStatus)
        let decryption = DecryptionService(device: context.own, creator: creator, sources: sources, requests: context.access.keyRequests)
        let encryptionContext = EncryptionContext(
            device: context.own, facts: facts, policy: sharingPolicy, homeserverClock: context.homeserverClock, time: lease.time, onlineTime: lease.onlineTime)
        let release = BlockedSendRelease(context: encryptionContext, kinds: kinds)
        let room = VerificationRoomSends(account: context.user, creator: creator, chats: context.access.verificationChats)
        let verification = VerificationService(
            device: context.own, creator: creator, clock: context.homeserverClock, room: room, release: release, access: context.access)
        // One per assembly: the identity operations mark the user's confirmed backup toggle where the sync's
        // `m.key_backup` reads it (`BackupToggleConfirmations`).
        let toggles = BackupToggleConfirmations()
        let consumers: [any ToDeviceConsumer] = [
            VerificationToDeviceConsumer(service: verification, receipt: SecretReceipt(device: context.own, creator: creator)),
            RoomKeyBundleConsumer(clock: context.homeserverClock),
        ]
        return CryptoServices(
            facts: facts, decryption: decryption, verification: verification,
            ingest: CryptoIngest(
                device: context.own, creator: creator, sources: sources, consumers: consumers,
                keyBackup: context.access.keyBackupPreference(creator: creator, toggles: toggles), arrivals: context.arrivals, requests: context.access.keyRequests,
                clock: context.homeserverClock),
            encryptionContext: encryptionContext, encryption: EncryptionService(context: encryptionContext, creator: creator), release: release,
            gate: IdentityGate(creator: creator), keys: KeyMaintenance(creator: creator), backupToggles: toggles)
    }

    /// Every intent kind of DC, EI and ES's account operations, built over `services`, creators over `registry`, the
    /// lease's identity session `identity` (3PID binding, third-party invites) and its send context `send`.
    private static func kinds(
        context: AccountContext, lease: LeaseParts, services: CryptoServices, registry: IntentKindRegistry, identity: IdentitySession,
        send: SendContext
    ) throws(CompositionFailure) -> IntentKindRegistry {
        var kinds = IntentKindRegistry()
        let creator = IntentCreator(kinds: registry)
        let sender = context.sender
        let me = context.user
        let own = context.own
        let custody = lease.custody
        let editor = SharedDocumentEditor(account: me, accountKey: context.key, sender: sender)
        let marker: SharedDocumentMarkerEditor
        do {
            marker = try SharedDocumentMarkerEditor(device: context.account.deviceId, editor: editor)
        } catch {
            throw .markerKey(error)
        }
        do throws(IntentRegistrationError) {
            let steps = StateSnapshotSteps(sender: sender, account: context.key, readers: lease.readers, paths: context.store.paths, ingest: RoomStateIngest(account: me))
            try kinds.register(RepairRoomKind(steps: steps, account: me, projections: lease.projections))
            try kinds.register(RefreshRoomStateKind(steps: steps))
            try kinds.register(ResolveSendersKind(sender: sender, account: context.key, ownServer: me.server))
            try kinds.register(
                LoadMembersKind(
                    sender: sender, account: context.key, paths: context.store.paths,
                    parts: StatePartsWait(readers: lease.readers, feed: lease.feed, time: lease.time)))
            try kinds.register(
                VerifyOwnMembershipKind(
                    sender: sender, account: context.key, user: me, kinds: registry, acceptance: context.access.directAcceptance))
            try kinds.register(PublishMarkerKind(account: me, accountKey: context.key, sender: sender))
            try kinds.register(PublishTypingKind(account: me, accountKey: context.key, sender: sender))
            try kinds.register(PublishPresenceKind(account: me, accountKey: context.key, sender: sender))
            let settlement = FetchedEventSettlement(account: me, payloads: DecryptionPayloads(decryption: services.decryption))
            let exchange = PageExchange(
                sender: sender, account: context.key, writer: lease.writer, settlement: settlement, anomalies: RoomAnomalies(kinds: registry), time: lease.time)
            try kinds.register(NotificationGapFillKind(exchange: exchange, readers: lease.readers, work: LedgerGapFillWorkSource(), throttle: GapFillThrottle()))
            try kinds.register(UnignoreRefetchKind(sender: sender, account: context.key, writer: lease.writer, settlement: settlement, time: lease.time))
            try kinds.register(UnignoreMembershipKind(
                    sender: sender, account: context.key, kinds: registry, time: lease.time, versions: StoredServerVersions(readers: lease.readers)))
            try HistoryFills(controller: historyController(context: context, lease: lease, exchange: exchange, settlement: settlement), readers: lease.readers)
                .register(into: &kinds)
            try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
            try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
            try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody, clock: context.homeserverClock))
            try kinds.register(QueryKeysKind(
                device: own, sender: sender, changes: context.access.keyChanges,
                answers: ListAnswerFanOut([services.verification, DeferredShareWake(creator: creator)]), clock: context.homeserverClock))
            try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody, opened: OwedShareWake(creator: creator)))
            try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: lease.readers))
            try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
            try kinds.register(CancelKeyRequestKind(device: own, sender: sender, custody: custody))
            try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, creator: creator))
            try kinds.register(CompleteSharesKind(context: services.encryptionContext, creator: creator))
            try kinds.register(UploadSignaturesKind(device: own, sender: sender, flows: services.verification, creator: creator))
            try kinds.register(ReadBackupVersionKind(device: own, sender: sender))
            try kinds.register(BackupFetchKind(device: own, sender: sender, decryption: services.decryption, creator: creator))
            try kinds.register(
                ShareHistoryKind(
                    device: own, sender: sender, facts: services.facts, staging: context.store.paths.stagingFolder, readers: lease.readers,
                    decryption: services.decryption, creator: creator))
            try kinds.register(
                IdentityOperationsKind(
                    context: IdentityOperationContext(
                        device: own, sender: sender, editing: SharedDocumentSecretEditor(editor: editor, device: own.device), backupJobs: BackupJobs(),
                        progress: BackupRowWaiter(readers: lease.readers, feed: lease.feed, time: lease.time), creator: creator,
                        backupToggles: services.backupToggles)))
            try kinds.register(ConfirmIdentityKind(marker: marker, retirements: RegistryRetirements(registry: lease.registry, account: context.key)))
            try AccountManagement.register(
                into: &kinds,
                context: OperationContext(
                    sender: sender, account: context.key, user: me, homeserver: context.account.homeserver,
                    facts: StoredPolicyFacts(readers: lease.readers, access: context.account.access), identity: .session(identity),
                    receipts: context.receipts))
            try kinds.register(
                ProfilePhotoKind(
                    context: ProfilePhotoContext(
                        sender: sender, transfers: context.transfers, account: context.key, user: me,
                        staging: ProfilePhotoStaging(staging: context.store.paths.stagingFolder), facts: StoredPolicyFacts(readers: lease.readers, access: context.account.access),
                        limit: StoredPolicyFacts(readers: lease.readers, access: context.account.access))))
            try SendPipeline(context: send, profile: context.access).register(into: &kinds)
            try roomAdmin(context: context, lease: lease, identity: identity).register(into: &kinds)
        } catch {
            throw .kinds(error)
        }
        return try context.registrations.kinds(
            kinds,
            lease: AddedKindContext(
                account: context.key, user: me, time: lease.time, readers: lease.readers, feed: lease.feed, paths: context.store.paths))
    }

    /// The pagination controller `sync.fillHistory` fills through (DC 12.1, agent access 6.4): the lease's page exchange
    /// with loaders over the same sender, readers, writer and settlement as the interface's controller
    /// (`AccountRuntime.paginationController`), so an agent's fill pages exactly as a scroll does. Its commits check the
    /// room's epoch and the gap's tokens like every page (Law 19), so a scroll and a fill of one gap never place a page
    /// twice.
    private static func historyController(context: AccountContext, lease: LeaseParts, exchange: PageExchange, settlement: FetchedEventSettlement)
        -> PaginationController
    {
        let focus = ContextLoader(
            sender: context.sender, account: context.key, readers: lease.readers, writer: lease.writer, settlement: settlement, time: lease.time)
        let threads = ThreadLoader(
            sender: context.sender, account: context.key, readers: lease.readers, writer: lease.writer, settlement: settlement, time: lease.time,
            route: context.access.threads)
        return PaginationController(exchange: exchange, readers: lease.readers, focus: focus, threads: threads)
    }

    /// The identity session of the lease, queuing its shared-document edits as intents of `kinds`: the first pass's
    /// session, over the empty registry, only lets the first pass build its kinds, which never run.
    private static func identity(context: AccountContext, lease: LeaseParts, kinds: IntentKindRegistry) -> IdentitySession {
        IdentitySession(
            account: context.key, user: context.user, sender: context.sender,
            storage: IdentitySessionStorage(
                readers: lease.readers, writer: lease.writer, context: lease.commitContext, documents: SharedDocumentImport(kinds: kinds)),
            languages: lease.languages)
    }

    /// DC's send context of the lease, whose room creations with addresses take their identity server credentials from
    /// `identity`.
    private static func sendContext(context: AccountContext, lease: LeaseParts, services: CryptoServices, identity: IdentitySession) -> SendContext {
        SendContext(
            device: context.own, sender: context.sender, transfers: context.transfers, facts: services.facts, encryption: services.encryption,
            verification: services.verification, custody: lease.custody, readers: lease.readers, feed: lease.feed, staging: context.store.paths.staging, temporary: context.temporary,
            uploadLimit: context.uploadLimit, versions: StoredServerVersions(readers: lease.readers), homeserverClock: context.homeserverClock,
            time: lease.time, identity: .session(identity), census: lease.census)
    }

    /// The room administration pipeline (`sync.roomAdmin`, `sync.migrateRoomSettings`) of the lease, whose third-party
    /// invitations take their identity server credentials from `identity`.
    private static func roomAdmin(context: AccountContext, lease: LeaseParts, identity: IdentitySession) -> RoomAdminPipeline {
        RoomAdminPipeline(
            context: RoomAdminContext(
                device: context.own, sender: context.sender, readers: lease.readers, feed: lease.feed, time: lease.time,
                identity: .session(identity)),
            successorWait: .standard, profile: context.access)
    }

    /// The sharing policy every lease's encryption applies (EI 1.18, owner decision 15): the stored setting, the room's
    /// override before the account's choice before `SharingPolicy.accountDefault`, read in each share's transaction.
    package static let sharingPolicy: any SharingPolicySource = StoredSharingPolicy()

    /// EI's local commands on trust and key sharing (EI 1.34): `e2ee.pin` (acknowledge a changed identity, withdraw a
    /// verification), whose acknowledgement reopens the sends it unblocks through `release`, and `e2ee.sharingPolicy`
    /// (`setSharingPolicy`), whose setting the next share of each room reads through `sharingPolicy`.
    package static func registerTrustCommands(into handlers: inout CommandHandlerRegistry, release: BlockedSendRelease)
        throws(CommandRegistrationError)
    {
        try handlers.register(PinCommandHandler(release: release))
        try handlers.register(SharingPolicyCommandHandler())
    }

    /// Every command handler over the complete `kinds`, the send pipeline's over the lease's send context `send`.
    private static func handlers(
        context: AccountContext, lease: LeaseParts, kinds: IntentKindRegistry, services: CryptoServices, identity: IdentitySession,
        send: SendContext
    ) throws(CompositionFailure) -> CommandHandlerRegistry {
        var handlers = CommandHandlerRegistry()
        do throws(CommandRegistrationError) {
            try SendPipeline(context: send, profile: context.access).register(into: &handlers, kinds: kinds)
            try roomAdmin(context: context, lease: lease, identity: identity).register(into: &handlers, kinds: kinds)
            try HistoryFills.register(into: &handlers, kinds: kinds)
            try MarkerImport(account: context.user, kinds: kinds, publication: context.access.markers).register(into: &handlers)
            try OwnEphemeralImport(kinds: kinds, publication: context.access.ephemeral).register(into: &handlers)
            try SharedDocumentImport(kinds: kinds).register(into: &handlers)
            try handlers.register(RepairRoomCommandHandler(anomalies: RoomAnomalies(kinds: kinds)))
            try handlers.register(LoadMembersCommandHandler(creator: IntentCreator(kinds: kinds)))
            try handlers.register(RoomStateRequestHandler(creator: IntentCreator(kinds: kinds)))
            try AccountManagement.registerHandlers(into: &handlers, kinds: kinds)
            try handlers.register(VerificationCommandHandler(service: services.verification))
            try registerTrustCommands(into: &handlers, release: services.release)
            try StorageCommandImport(clock: context.homeserverClock).register(into: &handlers)
            try HeldRoomImport().register(into: &handlers)
            try handlers.register(ActivityAttentionHandler())
            try handlers.register(ActivityReplyHandler(sends: SendRoomEventHandler(creator: IntentCreator(kinds: kinds))))
        } catch {
            throw .handlers(error)
        }
        return try context.registrations.handlers(handlers, kinds: kinds)
    }

    private static func register(_ migration: some DataMigration, into jobs: inout DeferredJobRegistry) throws(JobRegistrationError) {
        try jobs.register(DataMigrationJob(migration))
    }

    /// Every deferred job with its drain policy (backbone 10.3, DC 5.5, EI 1.34, PN 1.15), the schema's data migrations
    /// last (DC 2.6). A guest owner registers no backup, secret or salvage job (PN 1.3.7): a guest has no backup and no
    /// secrets, and salvages no retired store.
    private static func jobs(
        context: AccountContext, lease: LeaseParts, kinds: IntentKindRegistry, services: CryptoServices, creator: IntentCreator,
        backfills: [any DataMigration]
    ) throws(CompositionFailure) -> DeferredJobRegistry {
        var jobs = DeferredJobRegistry()
        let plaintext = DecryptedRelationPlaintext()
        do throws(JobRegistrationError) {
            try jobs.register(NotifyWorkJob(kinds: kinds))
            try jobs.register(NotifyPruneJob())
            try jobs.register(UnreadRecountJob(counts: UnreadCounts(account: context.user, plaintext: plaintext)))
            try jobs.register(
                UnreadRuleRevisionJob(
                    counts: UnreadCounts(account: context.user, plaintext: plaintext), relations: RelationsIndex(ownUser: context.user, plaintext: plaintext)))
            try jobs.register(LatestEventScanJob(ownUser: context.user, plaintext: plaintext, previewWords: context.vocabulary))
            try jobs.register(RoomListRekeyJob())
            try jobs.register(MemberNameRefoldJob())
            try jobs.register(RoomNameRuleRevisionJob())
            try jobs.register(
                ProjectionAuditJob(
                    audit: ProjectionAudit(registry: lease.registryOfProjections, readers: lease.readers), anomalies: RoomAnomalies(kinds: kinds),
                    pacing: IdleAuditPacing(idle: lease.inputIdle, time: lease.time)))
            try jobs.register(SearchIndexJob(plaintext: DecryptedPayloadSearchSource(), clock: HomeserverReceiveClock(clock: context.homeserverClock)))
            try jobs.register(SearchVerificationJob())
            try jobs.register(RedecryptJob(decryption: services.decryption))
            try jobs.register(
                ImportBundleJob(
                    device: context.own, media: bundleMedia(context: context, lease: lease), decryption: services.decryption,
                    facts: services.facts, creator: creator, clock: context.homeserverClock))
            try jobs.register(ExportKeysJob(exports: context.exports))
            try jobs.register(ImportKeysJob(imports: context.imports, decryption: services.decryption, census: lease.census))
            try jobs.register(AnswerRequestsJob(device: context.own, creator: creator))
            try jobs.register(KeyReRequestJob(device: context.own, creator: creator, policy: context.access.keyRequests))
            try jobs.register(HistoryKeyRequestJob(decryption: services.decryption, time: lease.time))
            try jobs.register(KeyCancellationJob(creator: creator))
            switch context.access {
            case .member:
                try jobs.register(BackupUploadJob(device: context.own, sender: context.sender, creator: creator))
                try jobs.register(BackupRestoreJob(device: context.own, sender: context.sender, decryption: services.decryption, creator: creator))
                try jobs.register(
                    SalvageRetiredJob(own: context.own, sources: lease.salvage, decryption: services.decryption, creator: creator, chunk: context.salvageChunk))
                try jobs.register(CarryHeldJob(account: context.user, kinds: kinds, sources: lease.held))
                try jobs.register(AnswerSecretRequestsJob(device: context.own, creator: creator))
            case .guest:
                break
            }
            try jobs.register(E2EEPruneJob(own: context.user, clock: context.homeserverClock))
            try jobs.register(RedactedMediaRemovalJob(cacheFolder: context.store.paths.mediaCache))
            try jobs.register(
                AccountCompaction.job(
                    decryption: services.decryption,
                    checkpointer: WALCheckpointer(writer: lease.writer, profile: context.role.connectionProfile, census: lease.census)))
            for migration in backfills {
                try register(migration, into: &jobs)
            }
        } catch {
            throw .jobs(error)
        }
        return jobs
    }

    /// The history bundles' media (EI 1.36): the account's media locator of the generation its stored server facts and
    /// access give, read anew for each bundle.
    private static func bundleMedia(context: AccountContext, lease: LeaseParts) -> LocatorBundleMedia {
        let readers = lease.readers
        let access = context.account.access
        return LocatorBundleMedia(transfers: context.transfers, scope: .account(context.key), staging: context.store.paths.stagingFolder) {
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            return stored?.mediaEndpointGeneration(for: access) ?? .unknown
        }
    }
}

/// The lease-scoped parts the assembly is built over.
package struct LeaseParts: Sendable {
    /// The fenced writer.
    package let writer: FencedWriter
    /// The readers.
    package let readers: ReaderPool
    /// The writer's change feed.
    package let feed: ChangeFeed
    /// The registered projections (repair rebuilds them).
    package let projections: [any Projection]
    /// Their registry (the projection audit).
    package let registryOfProjections: ProjectionRegistry
    /// The outbound custody of the lease (identity gate and custody mirror).
    package let custody: GateCustody
    /// The account registry (gate retirements).
    package let registry: AccountRegistry
    /// System-wide input idle time (the audit's pacing).
    package let inputIdle: any InputIdleSource
    /// The clocks.
    package let time: TimeSource
    /// The user's retired stores on this Mac, read before the lease's first transaction (`e2ee.salvageRetired`).
    package let salvage: any RetiredSalvageSources
    /// The user's retired guest stores, read with them (`sync.carryHeld`, DC 9.10).
    package let held: any HeldValueSources
    /// The commit context of a write the lease makes for a user's action (the identity session's).
    package let commitContext: @Sendable () -> CommitContext
    /// The user's preferred languages, most preferred first (an identity server's terms are shown in the first it
    /// offers).
    package let languages: [String]
    /// The process's census, where the lease's jobs meter what they hold (backbone 6.4).
    package let census: ResourceCensus
    /// The process's time online so far (`ProcessConditions.onlineTime`), which the bounds of a send's waits for the
    /// server count; nil where nobody follows the path.
    package let onlineTime: @Sendable () -> Duration?

    /// Parts from their values; all time counts as online unless the root gives the process's.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, projections: [any Projection], registryOfProjections: ProjectionRegistry,
        custody: GateCustody, registry: AccountRegistry, inputIdle: any InputIdleSource, time: TimeSource, salvage: any RetiredSalvageSources,
        held: any HeldValueSources, commitContext: @escaping @Sendable () -> CommitContext, languages: [String],
        census: ResourceCensus = .standalone(), onlineTime: @escaping @Sendable () -> Duration? = { nil }
    ) {
        self.census = census
        self.onlineTime = onlineTime
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.projections = projections
        self.registryOfProjections = registryOfProjections
        self.custody = custody
        self.registry = registry
        self.inputIdle = inputIdle
        self.time = time
        self.salvage = salvage
        self.held = held
        self.commitContext = commitContext
        self.languages = languages
    }
}

/// EI's services of one lease, over the complete registry.
package struct CryptoServices: Sendable {
    /// DC's room facts as EI reads them.
    package let facts: DataCoreRoomFacts
    /// Decryption and the undecryptable index.
    package let decryption: DecryptionService
    /// Verification flows.
    package let verification: VerificationService
    /// The sync batch's crypto ingest.
    package let ingest: CryptoIngest
    /// The encryption context.
    package let encryptionContext: EncryptionContext
    /// The encryption service.
    package let encryption: EncryptionService
    /// Reopens the sends a settled identity pin no longer blocks (EI 1.18).
    package let release: BlockedSendRelease
    /// The identity gate.
    package let gate: IdentityGate
    /// Key maintenance.
    package let keys: KeyMaintenance
    /// Where the identity operations mark the user's confirmed backup toggle for the sync's `m.key_backup`.
    package let backupToggles: BackupToggleConfirmations
}
