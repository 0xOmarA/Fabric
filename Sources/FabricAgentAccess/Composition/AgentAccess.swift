internal import FabricAccount
package import FabricCore
package import FabricMCP
package import FabricNotify
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import Foundation
internal import os

/// Everything agent access needs from its process (agent access 2.6). The agent role and the test host build one;
/// nothing else constructs the server's parts (lint L35, AA-L5), so the system suites test the composition that ships.
package struct AgentAccessParts: Sendable {
    /// The catalog's entries: production's (`AccessCatalog.productionEntries`), or production's plus the fixtures' in
    /// the test host. `compose` builds and checks the catalog (5.8).
    package let catalog: [AccessCatalogEntry]
    /// `XPCAccessListener` in the agent; `HostAccessListener` in `FabricHost`.
    package let listener: any MCPListener
    /// Readers, submitters, request senders, change feeds and facts for every account, whoever owns it.
    package let accounts: ProcessAccess
    /// The registry's `agent_access` module (grants, clients, control requests), read only.
    package let accessRegistry: AgentAccessRegistry
    /// This Mac's device preferences in `registry.sqlite`, read only: what `QueryContext.device` reads (5.4).
    package let devicePreferences: DevicePreferences
    /// `agent.sqlite`: requests, steps, operations, quotas, activity and the catalog summary (the agent is its only
    /// writer).
    package let agentStore: AgentStatusStore
    /// The Keychain anchor of the current grant set (4.3), read only.
    package let grantAnchor: any GrantAnchorReading
    /// Posts the approval requests' notices (`AccessRecords`), each new Fabric-side step's (`CommandGateway`), the
    /// attention notice of each operation that waits for the user (`AttentionNotices`) and the coalesced notice of each
    /// message an approved client sent (`SentNotices`).
    package let notices: any AgentAccessNotices
    /// Where the demanded accounts go: the serving lifecycle's `ServingStanding.apply(.demand(_:))` (2.4).
    package let demand: any AccessDemandSink
    /// `storeCommitted`, `agentAccessChanged`, `accountsChanged`.
    package let signals: any ProcessSignals
    /// Clock for deadlines, rate buckets, timestamps and the tracked tasks.
    package let clock: TimeSource
    /// App Nap assertions around calls (never around waits).
    package let activity: any ActivityAssertions
    /// The running build, which the catalog summary names.
    package let build: BuildStamp
    /// The registered command kinds whose statuses operations read (production, plus fixtures in the test host).
    package let kinds: RegisteredKinds
    /// The rate limits: `standard`, or `lifted` for the counted benchmark only (`--rate-limits lifted`, AA-B8).
    package let rates: RateLimitMode
    /// The entries of one page of the list methods: `standard` (50) as the agent ships, `fixtureCatalog` (8) in the
    /// test host serving the fixtures (7.1).
    package let listPageSize: ListPageSize
    /// How the cancel route cancels an imported command of each cancellable kind (7.3): production's, plus the fixture
    /// kinds' in the test host composed with them (`FabricHost --registrations fixtures`).
    package let cancels: CancelValues
    /// Client identities that open custom-scheme URL elicitations besides `InteractionQuirks`' (7.4): none in
    /// production; the kit's `.claudeCode` test identity in the fixture composition, so AA-I5 and AA-S5 drive the URL
    /// route while every production identity keeps the default.
    package let urlIdentities: Set<String>

    /// Parts from their values; `cancels` and `urlIdentities` are production's unless a test host adds to them.
    package init(
        catalog: [AccessCatalogEntry], listener: any MCPListener, accounts: ProcessAccess, accessRegistry: AgentAccessRegistry,
        devicePreferences: DevicePreferences, agentStore: AgentStatusStore, grantAnchor: any GrantAnchorReading, notices: any AgentAccessNotices,
        demand: any AccessDemandSink, signals: any ProcessSignals,
        clock: TimeSource, activity: any ActivityAssertions, build: BuildStamp, kinds: RegisteredKinds, rates: RateLimitMode,
        listPageSize: ListPageSize, cancels: CancelValues = .production, urlIdentities: Set<String> = []
    ) {
        self.cancels = cancels
        self.urlIdentities = urlIdentities
        self.catalog = catalog
        self.listener = listener
        self.accounts = accounts
        self.accessRegistry = accessRegistry
        self.devicePreferences = devicePreferences
        self.agentStore = agentStore
        self.grantAnchor = grantAnchor
        self.notices = notices
        self.demand = demand
        self.signals = signals
        self.clock = clock
        self.activity = activity
        self.build = build
        self.kinds = kinds
        self.rates = rates
        self.listPageSize = listPageSize
    }
}

/// Whether the rate buckets apply (agent access 12.1, 17.3).
package enum RateLimitMode: Sendable, Hashable {
    /// Every bucket applies: every production composition.
    case standard
    /// The buckets are lifted: only the test host's `--rate-limits lifted`, for AA-B8's counted runs.
    case lifted
}

/// The agent-access server as it ships (agent access 2.1, 2.6).
package enum AgentAccess {
    /// Builds the server; it does no work until `run()` and holds nothing per account until a request needs it. A
    /// catalog that fails its invariants (5.8) throws, so the caller logs a `fault`, keeps the server off and goes on
    /// delivering notifications.
    package static func compose(_ parts: AgentAccessParts) throws(CatalogFailure) -> AgentAccessService {
        let catalog = try AccessCatalog(entries: parts.catalog)
        let access = parts.accounts
        let time = parts.clock
        let sources = ProcessAccountSources(access: access, migrations: .empty)
        let keys = ProcessAccessKeys(access: access)
        let clocks = ProcessServerClocks(access: access)
        let grants = AgentAccessGrants(
            registry: parts.accessRegistry, anchor: parts.grantAnchor, sealing: keys, rooms: ProcessGrantRoomVisibility(access: access))
        let work = AccessWork()
        let directory = RegistryGrantDirectory(
            grants: grants, users: RegistryGrantedUsers(registry: access.registry), extraURLIdentities: parts.urlIdentities, work: work)
        let relays = AccountChangeRelays()
        let operations = ProcessOperationsSource(access: access, kinds: parts.kinds, relays: relays)
        let limiter = AccessRateLimiter(time: time, lifted: parts.rates == .lifted)
        let feeds = AccessChangeFeeds(time: time)
        let quotas = AgentStoreQuotas(store: parts.agentStore, clock: clocks)
        let steps = StepServices(
            store: parts.agentStore, answers: grants, grants: grants, serverClock: clocks, elicitations: StepElicitations(feeds: feeds),
            displays: StepDisplaySealer(sealing: keys, kinds: parts.kinds))
        let sent = SentNotices(time: time, sends: operations, choices: GrantSendNoticeChoices(grants: grants), notices: parts.notices)
        let gateway = CommandGateway(
            operations: SendNoticingOperations(base: operations, sends: sent), index: parts.agentStore, keys: keys, limiter: limiter, time: time, cancels: parts.cancels, steps: steps,
            quotas: quotas, reads: sources, notices: parts.notices)
        let demand = AccessDemand(time: time, operations: operations, sink: parts.demand)
        let attention = AttentionNotices(time: time, operations: operations, names: GrantClientNames(grants: grants), notices: parts.notices)
        let signal = ActivitySignal(signals: parts.signals, time: time)
        let settler = ActivitySettler(
            store: parts.agentStore, operations: gateway, changes: { operations.changes(of: $0) }, sealing: keys, clock: clocks, signal: signal, time: time)
        let requests = AgentStoreRequests(store: parts.agentStore) { await Self.keyrings(of: access, keys: keys) }
        let unapproved = UnapprovedCalls(
            time: time,
            sink: NoticedRequests(requests: requests, notices: parts.notices, time: time, recorded: { await signal.changed() }) {
                [registry = parts.accessRegistry] in
                NoticedRequests.notices(under: try? await registry.accessPreference())
            })
        let records = AccessRecords(
            unapproved: unapproved,
            activity: AgentStoreActivity(store: parts.agentStore, sealing: keys, clock: clocks, signal: signal, opened: { await settler.opened($0) }))
        let events = EventHub(
            catalog: catalog, journal: ProcessArrivalJournals(access: access), ignored: ProcessIgnoredSenders(access: access), visibility: grants,
            reads: { account in AccountDerivationReads(account: account, access: access) }, keys: keys, time: time)
        let transfers = BridgeTransferDirectory()
        let files = FileServices(
            policy: FileReadPolicy.ofThisMac(dataRoot: access.paths), quota: quotas, transfers: RelayFileTransfers(directory: transfers),
            staging: ProcessStagingFolders(paths: access.paths, census: ResourceCensus(activity: time.activity)))
        let server = AccessServer(
            catalog: catalog, grants: directory, facts: sources, limiter: limiter, info: ServerInfo(name: "fabric", title: "Fabric", version: Self.version),
            commands: gateway, activity: parts.activity, demand: demand, confirmations: ConfirmationLedger(epoch: AgentStartEpoch(time: time), time: time),
            files: files, records: records, events: events, device: DeviceReads(source: parts.devicePreferences), work: work,
            listPageSize: parts.listPageSize)
        let approvals = ApprovalEventRecorder(
            store: parts.agentStore,
            serverTime: { account in
                guard case .known(let now) = await clocks.now(on: account) else {
                    return nil
                }
                return now
            }, anyTime: { await clocks.nowOnAnyAccount() }, signal: signal)
        return AgentAccessService(
            parts: parts, catalog: catalog, server: server, grants: grants, bounds: ConnectionBounds(grants: directory), transfers: transfers, relays: relays,
            operations: operations, demand: demand, attention: attention, sent: sent, requests: requests, unapproved: unapproved, approvals: approvals, signal: signal, keys: keys,
            clocks: clocks, work: work, settler: settler)
    }

    /// The version `initialize` reports.
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    /// The keyrings of the accounts registered now (4.3, 11): what request rows and control requests are MAC'd under.
    /// Each account's sealing key is made available first, since the agent owns no account while the app runs and a
    /// request signed under no key would read as damaged to the app.
    static func keyrings(of access: ProcessAccess, keys: ProcessAccessKeys) async -> [AccessKeyring] {
        let accounts: [AccountKey]
        do {
            accounts = try await access.registry.accounts().map(\.key)
        } catch {
            Log.agentAccess.error("the registry could not be read for the accounts' keys: \(cases: error)")
            return []
        }
        for account in accounts {
            await access.ensureSealingKey(of: account)
        }
        return accounts.map { AccessKeyring(account: $0, source: keys) }
    }
}

/// The composed agent-access server (agent access 2.1): `run()` is the process-long child task of the agent's task
/// root, a sibling of the lifecycle and never a child of an episode, so connections survive episodes.
///
/// At start, in this order: the catalog summary is published in `agent.sqlite` in one transaction (4.3), the activity
/// log is started for the registered accounts (11) and the pending control requests are applied; then the listener's
/// connections are served, each account's change source relayed to the event hub and the operation follow-ups, and
/// every `agentAccessChanged` makes the registered accounts' sealing keys available (the agent may own none of them),
/// re-reads the grants, records approval events, applies control requests, withdraws steps the new grants refuse,
/// settles every open step against its answer (an Allow the app recorded submits the step's command), refollows the
/// granted accounts' demand, attention and send notices and tells listening clients their listing changed. An
/// `accountsChanged` re-signs the request rows for the accounts registered now.
///
/// ```swift
/// let service = try AgentAccess.compose(parts)
/// group.addTask("agent.access") { await service.run() }
/// ```
package actor AgentAccessService {
    /// The parts it was composed from.
    private let parts: AgentAccessParts
    /// The catalog `compose` built and checked.
    package nonisolated let catalog: AccessCatalog
    /// The handler.
    package nonisolated let server: AccessServer
    /// The reads of the catalog and of the grant set the server made (17.3's `accessWork`).
    package nonisolated let work: AccessWork
    /// The verified grants.
    private let grants: AgentAccessGrants
    /// The per-client and unapproved connection bounds (12.2).
    private let bounds: ConnectionBounds
    /// The bridges' file transfers by connection (7.7), shared by the protocol layer and step 11, and the stats and reads
    /// they made (17.3's `bridgeTransfers`).
    package nonisolated let transfers: BridgeTransferDirectory
    /// The approval events of the activity log (11).
    private let approvals: ApprovalEventRecorder
    /// The accounts' change relays.
    private let relays: AccountChangeRelays
    /// The command side, whose inboxes are closed for an account that is logged out.
    private let operations: ProcessOperationsSource
    /// The demanded accounts.
    private let demand: AccessDemand
    /// The attention notices of operations that wait for the user.
    private let attention: AttentionNotices
    /// The notices of the messages approved clients sent.
    private let sent: SentNotices
    /// Brings the activity rows of unfinished operations up to date.
    private let settler: ActivitySettler
    /// The request rows.
    private let requests: AgentStoreRequests
    /// The unapproved clients' requests this process remembers, forgotten when Remove… or Forget All Apps… deletes them.
    private let unapproved: UnapprovedCalls
    /// Each account's homeserver clock, which dates the entries a clear or a forget leaves.
    private let clocks: ProcessServerClocks
    /// The coalescer of the activity pane's `agentStatusChanged`.
    private let signal: ActivitySignal
    /// The accounts' keys.
    private let keys: ProcessAccessKeys

    /// A service of its parts; only `AgentAccess.compose` builds one.
    fileprivate init(
        parts: AgentAccessParts, catalog: AccessCatalog, server: AccessServer, grants: AgentAccessGrants, bounds: ConnectionBounds,
        transfers: BridgeTransferDirectory, relays: AccountChangeRelays, operations: ProcessOperationsSource, demand: AccessDemand, attention: AttentionNotices, sent: SentNotices,
        requests: AgentStoreRequests, unapproved: UnapprovedCalls,
        approvals: ApprovalEventRecorder, signal: ActivitySignal, keys: ProcessAccessKeys, clocks: ProcessServerClocks, work: AccessWork,
        settler: ActivitySettler
    ) {
        self.settler = settler
        self.unapproved = unapproved
        self.clocks = clocks
        self.work = work
        self.parts = parts
        self.catalog = catalog
        self.transfers = transfers
        self.approvals = approvals
        self.server = server
        self.grants = grants
        self.bounds = bounds
        self.relays = relays
        self.operations = operations
        self.demand = demand
        self.attention = attention
        self.sent = sent
        self.requests = requests
        self.signal = signal
        self.keys = keys
    }

    /// Serves until the calling task is cancelled (the process ends without draining, 2.1). The signal stream is taken
    /// before the start-up work, so an `agentAccessChanged` or `accountsChanged` another process posts while it runs is
    /// buffered and handled after it; both handlers read everything again, so a signal the start already saw costs one
    /// more pass and changes nothing.
    package func run() async {
        let incoming = parts.signals.incoming()
        await start()
        let bounds = bounds
        let mcp = MCPServer(
            listener: parts.listener, handler: server, transfers: transfers, admit: { await bounds.admit($0) }, release: { await bounds.release($0) })
        let server = server
        let access = parts.accounts
        let relays = relays
        let activity = parts.clock.activity
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("access.mcpServer") { await mcp.run() }
            group.addTask("access.relays") {
                await relays.run(access: access, activity: activity) { account in await server.journalChanged(account) }
            }
            group.addTask("access.signals") { await self.follow(incoming) }
            _ = await group.next()
            group.cancelAll()
        }
        await demand.stop()
        await attention.stop()
        await sent.stop()
        await settler.stop()
        await signal.stop()
    }

    /// The start-up work of 4.3 and 11, before the server takes calls.
    private func start() async {
        do {
            if let summary = catalog.summary(build: parts.build) {
                try await parts.agentStore.publishCatalogSummary(summary)
            }
        } catch {
            Log.agentAccess.error("the catalog summary could not be published: \(cases: error)")
        }
        let registered = await registeredAccounts()
        do {
            try await parts.agentStore.startActivityLog(registered: registered)
        } catch {
            Log.agentAccess.error("the activity log could not be started: \(cases: error)")
        }
        await accessChanged()
        await settler.load()
        lastKeyrings = await AgentAccess.keyrings(of: parts.accounts, keys: keys)
    }

    /// The keyrings the request rows were last signed under, for an account added later (4.3).
    private var lastKeyrings: [AccessKeyring] = []

    /// Handles the signals that change agent access.
    private func follow(_ signals: TrackedStream<ProcessSignal>) async {
        for await signal in signals {
            switch signal {
            case .agentAccessChanged:
                await accessChanged()
            case .accountsChanged:
                await accountsChanged()
            case .storeCommitted, .ownershipReleased, .commandsSubmitted, .yieldRequested, .activationRequested, .sealingAccessRequested,
                .logExportRequested, .logExportWritten, .quitRequested, .agentStatusChanged:
                break
            }
        }
    }

    /// A change of agent access (4.4 step 6, 4.6, 4.7, 11). The registered accounts' sealing keys are made available
    /// first, so the grants verify while the app owns every account. After the steps the new grants refuse are
    /// withdrawn, the step runner settles every open step against its answer: the app's step sheet records an answer
    /// and posts `agentAccessChanged`, so an Allow given while no call waits submits the step's command here.
    private func accessChanged() async {
        _ = await AgentAccess.keyrings(of: parts.accounts, keys: keys)
        await grants.noteChanged()
        let reading = await grants.current()
        _ = await approvals.observe(reading)
        let decisions = await AccessControlApplier(
            registry: parts.accessRegistry, store: parts.agentStore,
            accounts: { [parts, keys] in await AgentAccess.keyrings(of: parts.accounts, keys: keys) }, signals: parts.signals,
            now: { [clocks] in await clocks.nowOnAnyAccount() }
        ).applyPending()
        for decision in decisions where decision.verdict == .applied {
            switch decision.action {
            case .forgetClient(_, let client): await unapproved.forget(client)
            case .forgetAll: await unapproved.forgetAll()
            case .stepAnswer, .clearActivity: break
            }
        }
        do {
            try await server.accessChanged()
        } catch {
            Log.agentAccess.error("the steps could not be withdrawn after a change of access: \(cases: error)")
        }
        do {
            try await server.settleSteps()
        } catch {
            Log.agentAccess.error("the open steps could not be settled after a change of access: \(cases: error)")
        }
        let granted: Set<AccountKey>
        if case .verified(let set) = reading {
            granted = Set(set.grants.values.flatMap { $0.map(\.account) })
        } else {
            granted = []
        }
        await demand.follow(granted)
        await attention.follow(granted)
        await sent.follow(granted)
        await settler.follow(granted)
        await settler.settleAll()
    }

    /// An account was added or removed (4.3, 11).
    private func accountsChanged() async {
        await letGoOfLoggedOutAccounts()
        do {
            try await requests.accountsChanged(previous: lastKeyrings)
        } catch {
            Log.agentAccess.error("the request rows could not be signed for the accounts now: \(cases: error)")
        }
        lastKeyrings = await AgentAccess.keyrings(of: parts.accounts, keys: keys)
        await accessChanged()
    }

    /// Lets go of what this process opened on each account that is being logged out or is no longer registered (EI 1.11),
    /// so no reader pool, inbox or change relay of agent access keeps the account's files open once the logout journal
    /// wipes them (`ProcessAccess.forget(_:)`). A retired account keeps its store, which is read for salvage, and is kept.
    private func letGoOfLoggedOutAccounts() async {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await parts.accounts.registry.accounts()
        } catch {
            Log.agentAccess.error("the registry could not be read for the accounts to let go of: \(cases: error)")
            return
        }
        var gone = Set(lastKeyrings.map(\.account)).subtracting(rows.map(\.key))
        for row in rows {
            if case .loggingOut = row.stage {
                gone.insert(row.key)
            }
        }
        for account in gone {
            await parts.accounts.forget(account)
            operations.forget(account)
        }
    }

    /// The accounts registered now.
    private func registeredAccounts() async -> Set<AccountKey> {
        do {
            return Set(try await parts.accounts.registry.accounts().map(\.key))
        } catch {
            Log.agentAccess.error("the registry could not be read: \(cases: error)")
            return []
        }
    }
}
