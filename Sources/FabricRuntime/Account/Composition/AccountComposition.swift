internal import FabricAccount
package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricRichText
internal import FabricSearch
package import FabricStore
package import FabricSync
package import FabricVoIP
package import FabricWork

/// What `AccountRuntime` registers with an account store before any lease (backbone 10.3): the schema modules and
/// the projections, in the order of backbone 2.3's table, with `NotificationAlertSources` right after
/// `NotificationLedger` (W8.5 request, CR-W8-4) so verification and not-sent alerts are raised.
///
/// The projections read decrypted content through EI's stored results (`DecryptedPayloadReader` behind DC's,
/// ES's and FabricSearch's plaintext adapters), never decrypting themselves; the ledger reads the homeserver's
/// clock of the account. The intent kinds, command handlers and deferred jobs need the lease's writer and readers
/// and are assembled with the owner components (`OwnerAssembly`).
///
/// ```swift
/// let composition = try AccountComposition(context: context)
/// let writer = try FencedWriter(store: context.store, lease: lease, registry: composition.registry, ...)
/// ```
package struct AccountComposition: Sendable {
    /// The account store's modules, `core` first: core, work, sync, search, account, e2ee, voip, notify, edge.
    package let modules: SchemaModuleSet
    /// The projections in registration order.
    package let projections: [any Projection]
    /// The registry built from them.
    package let registry: ProjectionRegistry
    /// The notification ledger as registered.
    package let ledger: NotificationLedger

    /// The composition of `context`'s account, whose ledger meters its rankings in `census`: the process's
    /// (`RuntimeEnvironment.resources`) when a runtime builds it. `searchStage`, the search file writer's stage
    /// (`SearchFileOwner.stage`), joins the projections when the engine switch chose the search file.
    package init(context: AccountContext, census: ResourceCensus = .standalone(), searchStage: (any Projection)? = nil) throws(CompositionFailure) {
        try self.init(
            device: context.own, homeserverClock: context.homeserverClock, vocabulary: context.vocabulary, access: context.access,
            posting: context.posting, arrivals: context.arrivals, census: census, searchStage: searchStage)
    }

    /// The composition of `device`'s account from the parts the projections read: the homeserver's clock, the words of
    /// previews, the posting profile (agent access 2.4), the account's access profile (its Data Core variant and whether calls are offered) and its arrival journal (agent access 8.2). `init(context:)` passes its context's parts, so a test that builds
    /// these parts registers exactly the projections a running account registers. The ledger meters its rankings in
    /// `census`.
    package init(
        device: OwnDevice, homeserverClock: ObservedHomeserverClock, vocabulary: ProjectionVocabulary, access: AccessProfile,
        posting: PostingProfile = .standard, arrivals: ArrivalJournal = .notRecording(), census: ResourceCensus = .standalone(),
        searchStage: (any Projection)? = nil
    ) throws(CompositionFailure) {
        do {
            modules = try Self.accountModules()
        } catch {
            throw .modules(error)
        }
        let plaintext = DecryptedRelationPlaintext()
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: device.user, accountKey: device.account, plaintext: plaintext, authenticity: StoredMessageAuthenticity(device: device),
                homeserverClock: LedgerHomeserverClock(clock: homeserverClock), vocabulary: vocabulary, profile: access.dataCore,
                incomingCalls: access.incomingCalls, posting: posting, arrivals: arrivals, census: census), projectsActivity: true)
        self.ledger = ledger
        var projections: [any Projection] = [
            RelationsIndex(ownUser: device.user, plaintext: plaintext),
            RoomSummary(ownUser: device.user, plaintext: plaintext, previewWords: vocabulary),
            UnreadCounts(account: device.user, plaintext: plaintext),
            CallStateProjection(ownUser: device.user, plaintext: DecryptedCallPlaintext()),
            ledger,
            NotificationAlertSources(ledger: ledger, device: device),
            RoomListOrder(),
            SpaceGraph(),
            SearchIndex(ownUser: device.user, plaintext: DecryptedPayloadSearchSource(), clock: HomeserverReceiveClock(clock: homeserverClock)),
            ArrivalProjection(journal: arrivals),
        ]
        if let searchStage {
            projections.insert(searchStage, at: projections.count - 1)
        }
        self.projections = projections
        do {
            registry = try ProjectionRegistry(projections)
        } catch {
            throw .projections(error)
        }
    }

    /// The modules of an account store as this build registers them.
    package static func accountModules() throws(SchemaModuleSetError) -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self, EdgeModule.self])
    }
}

/// Why an account's composition could not be built (a Fabric bug: the registrations are fixed at compile time).
package enum CompositionFailure: Error, Sendable, Equatable {
    /// The module set is inconsistent.
    case modules(SchemaModuleSetError)
    /// The projections' stages or names are inconsistent.
    case projections(ProjectionRegistryError)
    /// An intent kind could not be registered (a lane-class or duplicate violation, lint L13).
    case kinds(IntentRegistrationError)
    /// A command handler could not be registered.
    case handlers(CommandRegistrationError)
    /// A deferred job could not be registered.
    case jobs(JobRegistrationError)
    /// The rollback marker's document key is not a valid event type.
    case markerKey(IdentifierError)
    /// The registrations of the chosen release could not be derived from this build's (`RegistrationRelease`).
    case release(RegistryVariantError)
}

/// The decrypted content of encrypted call events for ES's call-state projection (PN 1.9, V2): read from EI's
/// stored results, so an encrypted invite rings once its key arrived; it never decrypts.
package struct DecryptedCallPlaintext: CallPlaintextSource {
    /// EI's reader.
    private let reader = DecryptedPayloadReader()

    /// The source.
    package init() {}

    /// The decrypted payload of `event` as the transaction sees it.
    package func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallPlaintext {
        try Self.plaintext(of: try reader.read(event, in: txn))
    }

    /// The decrypted payload of `event` in a snapshot.
    package func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CallPlaintext {
        try Self.plaintext(of: try reader.read(event, in: snapshot))
    }

    /// The call view of one decryption state; a stored payload that does not read back is a corrupt row.
    private static func plaintext(of read: DecryptedRead) throws(StoreFailure) -> CallPlaintext {
        guard case .decrypted(let decrypted) = read else {
            return .notDecrypted
        }
        do {
            let contents = try decrypted.payload.contents()
            return .decrypted(DecryptedCallContent(type: contents.type.rawValue, content: contents.content))
        } catch {
            throw .corruptRow(RowLocation(module: .e2ee, column: "decrypted_event.payload", defect: .undecodableJSON))
        }
    }
}
