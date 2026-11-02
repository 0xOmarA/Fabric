import CryptoKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestTime
import FabricUI
import FabricVoIP
import FabricWork
import Synchronization
import Foundation

/// The app role composed in process over a scratch data root (ES E8: AppKit lays out windows and builds their
/// accessibility trees without showing anything): the production `AppComposition`, `AppProcess`, runtime, stores,
/// launch path and window, over a Keychain in memory, a wire that counts requests and has no network, a presenter that
/// shows nothing, hand-driven frames and windows kept off screen.
///
/// `signIn()` leaves an account as login does (a store bound to its sealing item, an Olm account, sealed credentials,
/// an `active` registry row); `seed` writes rooms and messages through DC's production writers (room state through
/// `RoomStateIngest`, events through `TimelineMerge` in sync commits) with the room-list projections, so the window reads
/// exactly what an owner's store holds.
///
/// Weaker oracle for what DC computes (the projections are DC's own, checked against tuwunel by DC's suites); these
/// tests check what the app role makes of them.
@MainActor
final class AppScene {
    /// The account's user.
    nonisolated static let me = try! UserId("@me:fabric.test")
    /// Another member.
    nonisolated static let alice = try! UserId("@alice:fabric.test")
    /// The access token the signed-in account's credentials hold, so a test can tell the account's requests from
    /// unauthenticated ones.
    nonisolated static let accessToken = AccessToken("app-role-token")
    /// The zone the scene's Mac starts in.
    nonisolated static let berlin = TimeZone(identifier: "Europe/Berlin")!

    /// The data root.
    let paths: FabricPaths
    /// The Keychain.
    let keychain = MemoryKeychain()
    /// The Keychain namespace of the scene.
    let namespace: KeychainNamespace
    /// The custodian over the Keychain, as the composition builds it.
    let custodian: KeyCustodian
    /// The wire.
    let transport = CountingTransport()
    /// The launch milestones.
    let milestones = RecordedMilestones()
    /// The window's frames.
    let frames = HandFrames()
    /// The queue's requests to bring the app forward.
    let activations = RecordedActivations()
    /// The exporter of Export Logs.
    let exports = RecordedExports()
    /// The file the save panel chooses.
    let exportFile: URL
    /// The browser sheets the sign-in opens.
    let browser = ScriptedBrowser()
    /// The answers to the window's questions.
    let prompts = ScriptedPrompts()
    /// The window's own settings.
    let preferences = MemoryWindowPreferences()
    /// The call media engine.
    let callMedia = ScriptedCallMedia()
    /// The System Settings panes the window asked for.
    let systemSettings = RecordedSettingsPanes()
    /// The Mac's time zone as the scene sets it (Berlin until a test moves it) and the center its changes are posted to.
    let macZone = HandTimeZone(AppScene.berlin)
    /// The operating-system parts.
    let system: AppSystem
    /// The AppKit parts.
    let parts: InterfaceParts

    /// A scene over a new scratch root whose accounts register `migrations`, posting through `presenter`, its process
    /// on the clocks of `time` with the backoff jitter `syncJitter` of its sync and intent engines (the system's clocks
    /// and random jitter unless a test drives a delay, such as sync's backoff or a send's retries, on a test clock, where
    /// fixed jitter makes the delay exact), observing the operating system's events from `systemEvents` (none unless a
    /// test changes the network path), reading positions for location messages from `location` (none unless a test sends
    /// one).
    init(
        migrations: DataMigrationSet = .current, presenter: any NotificationPresenter = QuietPresenter(), time: TimeSource = .system,
        syncJitter: SyncJitter = .random, systemEvents: any SystemEvents = NoSystemEvents(),
        location: any LocationSource = FixedLocationSource(.refused(.restricted))
    ) throws {
        let root = try TestScratch.newFolder(named: "app-root")
        paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        namespace = KeychainNamespace.testRun("w121-\(UUID().uuidString.prefix(8))")
        custodian = KeyCustodian(backend: keychain, namespace: namespace, time: .system)
        exportFile = try TestScratch.newFolder(named: "export").appending(path: "fabric-logs.txt")
        system = AppSystem(
            paths: paths, namespace: namespace, keychain: keychain, transport: transport, presenter: presenter, platformSignals: LocalOnlySignals(),
            systemEvents: systemEvents, inputIdle: RecentInput(), host: FixedHost(), build: BuildStamp(bytes: [1, 2, 1]), probe: NoHolderProbe(),
            registration: .skipped, migrations: migrations, time: time, syncJitter: syncJitter, location: location)
        parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: milestones, time: time, clock: Self.fixedInstants(), locale: Locale(identifier: "en_US_POSIX"), webSessions: browser,
            prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts)
    }

    /// The attention facts' instant clock: a manual clock nobody advances, so its reading never moves and a dwell or idle
    /// wait on it never ends by itself (the window's attention never depends on how long a test takes). U-APP-SCENE moves
    /// the scene onto one manual `TimeSource` for every clock.
    private static func fixedInstants() -> any InstantClock {
        TimeSourceInstantClock(ManualTimeSource().timeSource)
    }

    /// A composition of the scene, starting `signIn` by itself when no account exists.
    func composition(signIn: SuiteSignInChoice = .none) -> AppComposition {
        AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: signIn)
    }

    /// A composition of the scene whose milestones go to `recording` (one launch of several).
    func composition(recording: any LaunchRecording, signIn: SuiteSignInChoice = .none) -> AppComposition {
        let parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: recording, time: parts.time, clock: parts.clock, locale: Locale(identifier: "en_US_POSIX"), webSessions: browser,
            prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts)
        return AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: signIn)
    }

    /// A composition driving `scenario` at `pacing` over refreshes timed by a meter of the scene's frames, which dates
    /// them at `pace`, writing its result into `root`.
    func composition(scenario: PerfScenarioName, root: URL, pacing: PerfScenarioPacing, pace: RefreshPace) -> ScenarioLaunch {
        let meter = FrameMeter(base: frames, pace: pace)
        let parts = InterfaceParts(
            frames: meter, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: milestones, time: parts.time, clock: parts.clock, locale: Locale(identifier: "en_US_POSIX"), webSessions: browser,
            prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts)
        let recording = PerfScenarioRecording(base: milestones, name: scenario.rawValue, root: root) {}
        let composition = AppComposition(
            parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none,
            scenario: .drive(scenario, recording: recording, meter: meter, pacing: pacing, readings: SteppedPerfReadings()))
        return ScenarioLaunch(composition: composition, recording: recording, meter: meter)
    }

    /// Prepares `composition`'s window as `applicationWillFinishLaunching` does and starts its run.
    func launch(_ composition: AppComposition) -> Task<AppRunEnd, Never> {
        composition.prepareWindow()
        let system = system
        return Task { await composition.run(system) }
    }

    /// Runs the window's frames whenever the scheduler wants one and lets other main-actor work run otherwise, until
    /// `done` holds: for conditions that change outside frames too (a banner set by a model's read, a navigation that
    /// waits for another account's session).
    func settle(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if let source = frames.sources.last, source.running {
                source.refresh()
            }
            await Task.yield()
        }
    }

    /// Runs frames until the first frame was drawn.
    ///
    /// The composition records `firstFrame` after the frame that ended the gate, outside any frame, and a window with
    /// nothing else to draw (the sign-in form) asks for no further frame, so a loop that waits for the next frame could
    /// wait for one that never comes; this one runs a frame whenever the scheduler wants one and otherwise lets the
    /// composition's work run, until the milestone is recorded.
    func runUntilFirstFrame() async {
        await settle { milestones.index(of: "firstFrame") != nil }
    }

    /// Quits `composition` and waits for its run to end.
    func quit(_ composition: AppComposition, run: Task<AppRunEnd, Never>) async -> AppRunEnd {
        _ = await composition.quit()
        return await run.value
    }

    /// Records `room` of `account` as the window's last selection in `ui.sqlite`, as an earlier launch left it.
    func select(_ room: RoomId, of account: AccountKey) async throws {
        let state = try await UIStateFile.open(paths, sealing: ShownAccountSealing())
        try await SelectionStore(database: state.database).select(room, of: account)
    }

    /// A signed-in account as login leaves it, its tokens issued through `api`; a guest's (ES 1.4.7, EI 1.36) when
    /// `access` says so, its registry row and its credentials both of that access, as `AccountCreation` writes a guest.
    func signIn(access: TokenAccess = .member, api: CredentialAPI = .legacy) async throws -> RegisteredAccount {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let device = try DeviceId("APPROLEDEV")
        let store = StoreLocation(root: paths, account: account)
        let modules = try AccountComposition.accountModules()
        let storeID = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let key = (0..<32).map { UInt8(($0 * 11 + 5) % 256) }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        let host = FixedHost()
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: Self.me, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        let own = OwnDevice(user: Self.me, device: device, account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: UnreachableServer(), custody: OpenCustody()))
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        let tokens = IssuedTokens(access: Self.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        try await writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .background) else {
            throw AppSceneError.custody
        }
        try await writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            try CredentialsRecord.create(NewCredentials(api: api, tokens: tokens, access: access), in: &txn)
            try txn.setLifecycle(.initialized)
        }
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        let homeserver = try HomeserverURL(validating: "https://offline.invalid")
        let rowAccess: AccountAccess =
            switch access {
            case .member: .member
            case .guest: .guest
            }
        let row = try await registry.create(
            NewRegistration(key: account, userId: Self.me, deviceId: device, homeserver: homeserver, access: rowAccess, replaces: .original))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw AppSceneError.registry
        }
        return active
    }

    /// Joins every room of `rooms` in one commit, as one segment of a skeleton sync.
    func join(_ rooms: [SceneRoom], in account: AccountKey) async throws {
        let deltas = try rooms.map { try Self.delta(for: $0) }
        let ingest = RoomStateIngest(account: Self.me)
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
    }

    /// Stores an invite of the account to `room` from Alice, whose stripped state holds the room's name, its join rule
    /// and the account's own invite member event, and `extra` stripped events (JSON texts), as a sync's `invite` section
    /// leaves it.
    func invite(to room: RoomId, name: String, extra: [String] = [], in account: AccountKey) async throws {
        let stripped = [
            #"{"type":"m.room.name","state_key":"","sender":"@alice:fabric.test","content":{"name":"\#(name)"}}"#,
            #"{"type":"m.room.join_rules","state_key":"","sender":"@alice:fabric.test","content":{"join_rule":"invite"}}"#,
            #"{"type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"@alice:fabric.test","content":{"membership":"invite"}}"#,
        ] + extra
        let events = try stripped.map { text in Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root) }
        let delta = RoomDelta(
            room: room, section: .invite(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Ends the account's membership of the joined `room` as a sync's `leave` section does: the room's state gains
    /// `state` (`(type, content)` pairs sent by Alice) and the account's own member event `leave`, sent by `sender` with
    /// `reason`.
    func leave(_ room: RoomId, sender: UserId, reason: String?, state: [SceneState] = [], in account: AccountKey) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        var events: [Decoded<TimelineEvent>] = []
        for (index, extra) in state.enumerated() {
            events.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-left-state\#(index)","type":"\#(extra.type)","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000200000,"content":\#(extra.content)}"#,
                    in: room))
        }
        let reasonMember = reason.map { #","reason":"\#($0)""# } ?? ""
        events.append(
            try Self.event(
                #"{"event_id":"$\#(local)-leave","type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"\#(sender.rawValue)","origin_server_ts":1700000300000,"content":{"membership":"leave"\#(reasonMember)}}"#,
                in: room))
        let delta = RoomDelta(
            room: room, section: .leave, state: .after(StateBlock(events: events), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Gives `user`'s member event in the joined `room` the display name `name`, as a sync's `join` section does.
    func name(_ user: UserId, _ name: String, in room: RoomId, of account: AccountKey) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let member = try Self.event(
            #"{"event_id":"$\#(local)-named","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000400000,"content":{"membership":"join","displayname":"\#(name)"}}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [member]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Applies `deltas` in one commit with the room-list projections, each in its room's isolation.
    private func apply(_ deltas: [RoomDelta], in account: AccountKey) async throws {
        let ingest = RoomStateIngest(account: Self.me)
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
    }

    /// Places `messages` at the live ends of their rooms in one live sync commit, published to `feed`; `history` says
    /// whether the batch follows on from what the store holds or is a limited batch with older history above it.
    func sync(_ messages: [SceneMessage], in account: AccountKey, history: SceneSyncHistory = .continuous, feed: ChangeFeed = ChangeFeed()) async throws {
        var order: [RoomId] = []
        var byRoom: [RoomId: [SceneMessage]] = [:]
        for message in messages {
            if byRoom[message.room] == nil {
                order.append(message.room)
            }
            byRoom[message.room, default: []].append(message)
        }
        let edges: SyncTimelineEdges =
            switch history {
            case .continuous: SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s0"), epoch: 1)
            case .gapAbove(let token):
                SyncTimelineEdges(limited: .limited, prevBatch: try PaginationToken(token), requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s0"), epoch: 1)
            }
        let batches = try order.map { room in
            try ServerOrderedBatch(room: room, events: try (byRoom[room] ?? []).map { try $0.batchEvent() }, arrival: .liveSync, edges: .sync(edges))
        }
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await writeAsOwner(of: account, projections: true, origin: origin, feed: feed) { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                    case .applied: break
                    case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                    }
                }
            }
        }
    }

    /// Stores one room account-data event of `type` with `content` (a JSON object) for `room` in one live sync
    /// commit, through the room ingest's own writer (`RoomAccountDataIngest`, DC 6.4 step 5e), as a `/sync`
    /// response's `account_data` section delivers it to an earlier owner.
    func syncRoomAccountData(_ room: RoomId, type: String, content: String, in account: AccountKey) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await writeAsOwner(of: account, projections: true, origin: origin) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// Stores one global account-data event of `type` with `content` (a JSON object) as the first `/sync` response of
    /// a new store delivers it to an earlier owner, in one commit: the sync engine's own writer of the global section
    /// (`GlobalAccountData.write`), and the stream position that response's final unit records (`s1`, under the live
    /// filter's digest, so the next owner continues the stream). A read that waits for the first sync, such as the
    /// identity server choice (`m.identity_server`), then sees the event.
    func syncGlobalAccountData(type: String, content: String, in account: AccountKey) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let next = try SyncToken("s1")
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await writeAsOwner(of: account, projections: true, origin: origin) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
            try StreamPositionStore.advance(
                .skeleton(epoch: .first), to: next, filterDigest: SyncFilter.live(.app).digest, receipt: .unstamped, in: &txn)
        }
    }

    /// Runs `body` in one fenced write of `account`'s store as an earlier owner would have, with the room-list
    /// projections registered when `projections` says so, and releases the lease.
    func writeAsOwner(
        of account: AccountKey, projections: Bool, origin: CommitOrigin = .commandImport(TraceID.random()), feed: ChangeFeed = ChangeFeed(),
        _ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void
    ) async throws {
        let store = StoreLocation(root: paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let registry = projections ? try Self.projections() : .empty
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: custodian.sealingKey(for: account), feed: feed)
        do {
            _ = try await writer.write(origin, context: Self.context, body)
        } catch {
            await writer.release()
            throw error
        }
        await writer.release()
    }

    /// Records the server facts an earlier owner's refresh would have recorded: the server advertises `versions` and
    /// answered `/capabilities` with the JSON text `capabilities` (nil: never read); the media configuration and the
    /// authorisation metadata are not known. A later refresh the scene's wire does not answer keeps them (STARTUP-10).
    func recordFacts(versions: [String], capabilities: String? = nil, of account: AccountKey) async throws {
        let read: Knowledge<ServerCapabilities> =
            try capabilities.map { .known(try ServerCapabilities(json: try JSONDocument.parse(Array($0.utf8)).root)) } ?? .unknown(.notYetLoaded)
        let facts = ServerFacts(
            versions: .known(SupportedVersions(versions: versions)), capabilities: read, mediaConfig: .unknown(.notYetLoaded),
            authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
        try await writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(facts, in: &txn)
        }
    }

    /// Reads `account`'s store as any process may.
    func read<Value: Sendable>(_ account: AccountKey, _ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let pool = try ReaderPool(
            store: StoreLocation(root: paths, account: account), connections: ReaderCount(1), profile: .host, sealing: custodian.sealingKey(for: account))
        return try await pool.read(body).value
    }

    /// A reader pool of `account`'s store, as the window's surface opens it.
    func readers(of account: AccountKey) throws -> ReaderPool {
        try ReaderPool(
            store: StoreLocation(root: paths, account: account), connections: ReaderCount(1), profile: .host, sealing: custodian.sealingKey(for: account))
    }

    /// The kinds of the intents `account`'s store holds, in creation order.
    func intentKinds(of account: AccountKey) async throws -> [String] {
        try await read(account) { snapshot throws(StoreFailure) in
            try snapshot.query(IntentKinds.all, NoBindings())
        }
    }

    /// Waits until `account`'s store holds an intent of `kind`, reading the store again at every commit `feed` carries
    /// (the window's feed, which the relay keeps moving whoever owns the store); the suite's time limit bounds the wait.
    func waitForIntent(_ kind: String, of account: AccountKey, feed: ChangeFeed) async throws {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while try await !intentKinds(of: account).contains(kind) {
            guard await wakeups.next() != nil else {
                return
            }
            _ = subscription.drain()
        }
    }

    /// The states (`IntentState` codes) of `account`'s intents of `kind`, in creation order.
    func intentStates(_ kind: String, of account: AccountKey) async throws -> [Int64] {
        try await read(account) { snapshot throws(StoreFailure) in
            try snapshot.query(IntentStatesOfKind.byKind, kind)
        }
    }

    /// Waits until the states of `account`'s intents of `kind` satisfy `done`, reading them again at every commit `feed`
    /// carries; returns the states last read. The suite's time limit bounds the wait.
    func waitForIntentStates(
        _ kind: String, of account: AccountKey, feed: ChangeFeed, until done: ([Int64]) -> Bool
    ) async throws -> [Int64] {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        var states = try await intentStates(kind, of: account)
        while !done(states) {
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
            states = try await intentStates(kind, of: account)
        }
        return states
    }

    /// The activation URL of `event` in `room` of `account`, with the store's nids, as the poster writes it.
    func activationURL(of event: EventId, in room: RoomId, account: AccountKey) async throws -> ActivationURL {
        let target = try await read(account) { snapshot throws(StoreFailure) -> DestinationTarget? in
            guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return .event(room: roomNid, event: reference.nid, threadRoot: nil)
        }
        guard let target else {
            throw AppSceneError.notInterned
        }
        return ActivationURL(.notification(NotificationDestination(account: account, target: target)))
    }

    /// The room-list projections of DC, as the account composition registers them.
    nonisolated private static func projections() throws -> ProjectionRegistry {
        let plaintext = NoPlaintext()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        return try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext), RoomListOrder(), SpaceGraph(),
            CallStateProjection(ownUser: me, plaintext: DecryptedCallPlaintext()),
            SearchIndex(ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 1_800_000_000_000))),
        ])
    }

    /// The state delta that joins `room`.
    nonisolated private static func delta(for room: SceneRoom) throws -> RoomDelta {
        let local = String(room.room.rawValue.dropFirst().prefix { $0 != ":" })
        var state = [
            try event(
                #"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"\#(room.children.isEmpty ? "" : #","type":"m.space""#)}}"#,
                in: room.room),
            try event(
                #"{"event_id":"$\#(local)-name","type":"m.room.name","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":{"name":"\#(room.name)"}}"#,
                in: room.room),
        ]
        for child in room.children {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-child-\#(child.rawValue.dropFirst().prefix { $0 != ":" })","type":"m.space.child","state_key":"\#(child.rawValue)","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":{"via":["fabric.test"]}}"#,
                    in: room.room))
        }
        if let avatar = room.avatar {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-avatar","type":"m.room.avatar","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":{"url":"mxc://fabric.test/\#(avatar)"}}"#,
                    in: room.room))
        }
        for (index, extra) in room.state.enumerated() {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-state\#(index)","type":"\#(extra.type)","state_key":"","sender":"\#(extra.sender.rawValue)","origin_server_ts":1700000000000,"content":\#(extra.content)}"#,
                    in: room.room))
        }
        for (index, user) in ([me, alice] + room.others).enumerated() {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room.room))
        }
        return RoomDelta(
            room: room.room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: room.members))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
    }

    /// An event of `room` decoded from JSON text.
    nonisolated static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }

    /// A commit context.
    nonisolated static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// A composition driving a benchmark scenario.
@MainActor
struct ScenarioLaunch {
    /// The composition.
    let composition: AppComposition
    /// Where its result goes.
    let recording: PerfScenarioRecording
    /// The meter timing its refreshes.
    let meter: FrameMeter
}

/// The kinds of every intent, oldest first.
enum IntentKinds: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The kind.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT kind FROM intent ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// The states of the intents of one kind.
enum IntentStatesOfKind: StoreQuery {
    /// By kind.
    case byKind

    /// The kind.
    typealias Bindings = String
    /// The state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM intent WHERE kind = ? ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// A room a scene joins.
struct SceneRoom: Sendable {
    /// The room.
    let room: RoomId
    /// Its name.
    let name: String
    /// The rooms of the space, when the room is a space.
    let children: [RoomId]
    /// Joined members besides the account's user and Alice.
    let others: [UserId]
    /// The media ID of the room's avatar on `fabric.test`, when it has one.
    let avatar: String?
    /// Further state events of the room, set by Alice.
    let state: [SceneState]
    /// Whether the joining state block carried every member (`.complete`) or lazy-loaded them (`.lazy`, a skeleton's
    /// block): a lazily loaded room's member list stays partial until `/members` completes it.
    let members: MemberLoading

    /// A room, or a space of `children` when it names any, joined by the account's user, Alice and `others`, with the
    /// avatar `avatar` when given, the further state `state`, and its members loaded as `members` says.
    init(
        room: RoomId, name: String, children: [RoomId] = [], others: [UserId] = [], avatar: String? = nil, state: [SceneState] = [],
        members: MemberLoading = .complete
    ) {
        self.room = room
        self.name = name
        self.children = children
        self.others = others
        self.avatar = avatar
        self.state = state
        self.members = members
    }
}

/// How a scene's sync batch meets the history the store already holds.
enum SceneSyncHistory: Sendable {
    /// The batch follows on from the stored live end (not limited).
    case continuous
    /// A limited batch: older history the store lacks lies above it, reachable from this `prev_batch` token.
    case gapAbove(String)
}

/// One further state event of a scene room, with an empty state key.
struct SceneState: Sendable {
    /// Its event type.
    let type: String
    /// Its content as JSON text.
    let content: String
    /// Its sender: Alice unless a test names another (an upgrade's tombstone or create event from another server).
    var sender: UserId = AppScene.alice
}

/// One message a scene places.
struct SceneMessage: Sendable {
    /// Its room.
    let room: RoomId
    /// Its ID.
    let id: String
    /// Its event type.
    let type: String
    /// Its content as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64
    /// Its sender.
    var sender: UserId = AppScene.alice
    /// Its state key, for a state event placed in the timeline (a member event).
    var stateKey: String? = nil

    /// A text message from Alice.
    static func text(_ id: String, in room: RoomId, body: String, at timestamp: Int64) -> SceneMessage {
        SceneMessage(room: room, id: id, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: timestamp)
    }

    /// A text message from the account's own user, as another of its devices sent it.
    static func ownText(_ id: String, in room: RoomId, body: String, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: timestamp, sender: AppScene.me)
    }

    /// Alice's voice call invite for the account's user, `call` its call ID.
    static func callInvite(_ id: String, call: String, in room: RoomId, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.call.invite",
            content: #"{"call_id":"\#(call)","version":"1","party_id":"alicedev","lifetime":90000,"invitee":"@me:fabric.test","offer":{"type":"offer","sdp":"v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"}}"#,
            timestamp: timestamp)
    }

    /// A Megolm-encrypted message whose key this device never received.
    static func encrypted(_ id: String, in room: RoomId, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.room.encrypted",
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEnAcipher","session_id":"session-never-shared","sender_key":"c2VuZGVya2V5","device_id":"ALICEDEV"}"#,
            timestamp: timestamp)
    }

    /// The batch form DC merges.
    func batchEvent() throws -> BatchEvent {
        let key = stateKey.map { #","state_key":"\#($0)""# } ?? ""
        let json = #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)\#(key)}"#
        guard case .valid(let event, let raw) = try AppScene.event(json, in: room) else {
            throw AppSceneError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a scene could not be set up.
enum AppSceneError: Error {
    /// A registry transition was refused.
    case registry
    /// A test event's envelope did not decode.
    case undecodable(String)
    /// The new store's custody check did not find it usable.
    case custody
    /// An identifier the test placed is not interned.
    case notInterned
}

/// Decrypted payloads: none; every seeded message is clear or never decrypted.
final class NoPlaintext: RelationPlaintextSource {
    /// No payloads.
    init() {}

    /// Not decrypted.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }
}

/// A homeserver that refuses every request; the Olm account's first key upload is only queued.
struct UnreachableServer: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }
}

/// Outbound crypto may always run (the scene writes the account as login does).
struct OpenCustody: OutboundCustody {
    /// Allowed.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// The bench readings of a scene's scenario run: each uptime reading is one millisecond after the previous one and the
/// process's CPU time never moves, so a result's values are fixed by how many readings the driver took, never by how
/// fast the machine is.
final class SteppedPerfReadings: PerfReadings {
    /// The readings taken so far.
    private let taken = Mutex<UInt64>(0)

    /// Readings starting at zero.
    init() {}

    /// One millisecond after the previous reading.
    func uptime() -> UptimeInstant {
        UptimeInstant(nanoseconds: taken.withLock { taken in
            taken &+= 1
            return taken &* 1_000_000
        })
    }

    /// No CPU time.
    func processCPU() -> UInt64 {
        0
    }
}
