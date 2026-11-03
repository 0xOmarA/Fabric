import CryptoKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import FabricVoIP
import FabricWork
import Testing
import Foundation

/// The app role composed in process over a scratch data root (ES E8: AppKit lays out windows and builds their
/// accessibility trees without showing anything): the production `AppComposition`, `AppProcess`, runtime, stores,
/// launch path and window, over a Keychain in memory, a wire with no network, a presenter that shows nothing,
/// hand-driven frames and windows kept off screen.
///
/// The scene is deterministic (docs/TESTING.md 2): one `ManualTimeSource` (`time`) drives the process (`AppSystem`), its
/// custodian, its window's instant clock and the scene's own commits, so no timer of the app fires unless the test moves
/// the clock; the wire is the counting wire (`CountingTransport`) or an in-process homeserver (`MemoryHomeserver`) whose
/// requests wait for the test; and `settle(until:)` waits for events (a frame asked for, a milestone, a request leaving
/// or answered, an observed model change, the composition coming to rest) and fails at once when the composition is at
/// rest and the condition still does not hold.
///
/// `signIn()` leaves an account as login does (a store bound to its sealing item, an Olm account, sealed credentials,
/// an `active` registry row), cloned from a per-process template root signed in once per access and credential API;
/// `seed` writes rooms and messages through DC's production writers (room state through `RoomStateIngest`, events
/// through `TimelineMerge` in sync commits) with the room-list projections, so the window reads exactly what an owner's
/// store holds.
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
    /// The scene's one clock: every clock of the process reads it and its activity counts the composition's tasks.
    let time: ManualTimeSource
    /// What wakes `settle(until:)`: frames asked for, milestones, requests leaving and answered, observed changes.
    let wake: WakeSignal
    /// The custodian over the Keychain, as the composition builds it.
    let custodian: KeyCustodian
    /// The wire the process sends through.
    let wire: SceneWire
    /// The launch milestones.
    let milestones: RecordedMilestones
    /// The window's frames.
    let frames: HandFrames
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
    /// The external waits that only the test ends (`Activity.idle(exceptWaitsOn:)`): while the composition waits on
    /// nothing else, it is at rest. Requests a wire holds (`net.exchange`) are among them, and so is the Keychain lane while
    /// the test holds the sealing reads (`holdSealingReads(of:)`).
    private(set) var testEndedWaits: Set<String>
    /// What `settle` does when the scene comes to rest with its condition false.
    let restPolicy: SceneRestPolicy
    /// The wire's request count when each milestone was recorded, in milestone order.
    let requestsAtMilestones = RequestsAtMilestones()
    /// Whether `signIn()` already placed the account (a scene signs in one account).
    private var signedIn = false

    /// A scene over a new scratch root whose accounts register `migrations`, posting through `presenter`, its process
    /// on the clocks of `time` (a test that moves time itself passes its own source; otherwise the scene makes one, and
    /// a counting scene moves it to its next deadline whenever it rests short of a condition) with the backoff jitter
    /// `syncJitter` of its sync and intent engines (fixed jitter makes a delay the test drives exact), sending through
    /// `wire` (the counting wire unless the test answers as a homeserver), observing the operating system's events from
    /// `systemEvents` (none unless a test changes the network path), reading positions for location messages from
    /// `location` (none unless a test sends one).
    init(
        migrations: DataMigrationSet = .current, presenter: any NotificationPresenter = QuietPresenter(), time: ManualTimeSource? = nil,
        syncJitter: SyncJitter = .none, wire: SceneWireChoice = .counting, systemEvents: any SystemEvents = NoSystemEvents(),
        location: any LocationSource = FixedLocationSource(.refused(.restricted))
    ) throws {
        let wake = WakeSignal()
        let probe = RecordedHolderProbe()
        self.wake = wake
        self.probe = probe
        let root = try TestScratch.newFolder(named: "app-root")
        paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        namespace = KeychainNamespace.testRun("w121-\(UUID().uuidString.prefix(8))")
        let driver: SceneClockDriver = time == nil ? .scene : .test
        let time = time ?? ManualTimeSource()
        self.time = time
        custodian = KeyCustodian(backend: keychain, namespace: namespace, time: time.timeSource)
        exportFile = try TestScratch.newFolder(named: "export").appending(path: "fabric-logs.txt")
        milestones = RecordedMilestones(wake: wake)
        frames = HandFrames(wake: wake)
        let transport: any HTTPTransport
        switch wire {
        case .counting:
            let clock = time.continuous
            let counting = CountingTransport(wake: wake) { clock.now.offset }
            self.wire = .counting(counting)
            transport = counting
            testEndedWaits = Self.answeredByScriptedDoubles.union([SceneHomeserverWire.parkedExchange])
            restPolicy =
                switch driver {
                case .scene: .passesDeadlinesAtRest
                case .test: .waitsForTheTestsClock
                }
        case .homeserver:
            let server = MemoryHomeserver(time: ManualTimeSource())
            self.wire = .homeserver(server)
            transport = SceneHomeserverWire(server: server, wake: wake)
            testEndedWaits = Self.answeredByScriptedDoubles.union([SceneHomeserverWire.parkedExchange])
            restPolicy = .failsAtRest
        }
        system = AppSystem(
            paths: paths, namespace: namespace, keychain: keychain, transport: transport, presenter: presenter, platformSignals: LocalOnlySignals(),
            systemEvents: systemEvents, inputIdle: RecentInput(), host: FixedHost(), build: BuildStamp(bytes: [1, 2, 1]), probe: probe,
            registration: .skipped, migrations: migrations, time: time.timeSource, syncJitter: syncJitter, location: location)
        parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: milestones, time: time.timeSource, clock: TimeSourceInstantClock(time.timeSource), locale: Locale(identifier: "en_US_POSIX"),
            webSessions: browser, prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts)
        let counted = self.wire
        let requests = requestsAtMilestones
        milestones.observe { milestone in
            let count: Int =
                switch counted {
                case .counting(let transport): transport.count
                case .homeserver(let server): HTTPMethod.allCases.reduce(0) { $0 + server.count(matching: RequestPattern($1, pathPrefix: "/")) }
                }
            requests.record(milestone.kind, requests: count)
        }
    }

    /// The external waits the scene's scripted doubles end only when the test acts: the quit decision and the
    /// authentication stages the window's sheets wait for, the browser sheet, and the Mac's time-zone changes.
    nonisolated static let answeredByScriptedDoubles: Set<String> = [
        "app.quitDecision", "ui.uiaStage", "ui.webAuthentication", "settings.systemTimeZone",
    ]

    /// The counting wire; a scene answering as a homeserver has none, and asking for it is a mistake in the test.
    nonisolated var transport: CountingTransport {
        guard case .counting(let transport) = wire else {
            preconditionFailure("this scene answers as a homeserver: use `server`")
        }
        return transport
    }

    /// The in-process homeserver; a counting scene has none, and asking for it is a mistake in the test.
    nonisolated var server: MemoryHomeserver {
        guard case .homeserver(let server) = wire else {
            preconditionFailure("this scene runs the counting wire: use `transport`")
        }
        return server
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
    /// them at `pace`, writing its result into `root`; the driver's pauses sleep on the scene's clock.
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
            scenario: .drive(scenario, recording: recording, meter: meter, pacing: pacing, readings: SceneClockReadings(time.continuous)))
        return ScenarioLaunch(composition: composition, recording: recording, meter: meter)
    }

    /// Prepares `composition`'s window as `applicationWillFinishLaunching` does and starts its run as a tracked task of
    /// the scene's clock, so the scene sees the launch's work as the composition's.
    func launch(_ composition: AppComposition) -> Task<AppRunEnd, Never> {
        composition.prepareWindow()
        let system = system
        let run: @MainActor () async -> AppRunEnd = { await composition.run(system) }
        return time.activity.root("scene.run", operation: run)
    }

    /// Waits for the next event until `done` holds, running one of the window's frames after each event while the
    /// scheduler wants one (one frame per event, so a client that asks for a frame at every frame never keeps the main
    /// actor from the work it waits for). The events are a frame asked for, a milestone, a request leaving or answered,
    /// a change of a model `done` read (Observation), and the composition coming to rest: no tracked task busy and every
    /// external wait one only the test ends. What the scene does when it rests with `done` false is its rest policy
    /// (`SceneRestPolicy`): a homeserver scene fails there, at once, with the clock's report; a counting scene first fails
    /// the requests its wire parked and then, when it owns its clock, passes the next deadline, so time passes only
    /// while nothing else can happen, in deadline order, as it would on a machine that waits.
    func settle(until done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        await settle(observing: { observing(done) }, plain: { done() }, restingOn: [], policy: restPolicy, sourceLocation: sourceLocation)
    }

    /// `settle(until:)` that also counts the external waits `extra` as rest: waits the test knows only it ends now (an
    /// acquisition blocked on a lock a foreign holder keeps, `storeLock`), although they end by themselves in general.
    func settle(restingOn extra: Set<String>, sourceLocation: SourceLocation = #_sourceLocation, until done: () -> Bool) async {
        await settle(observing: { observing(done) }, plain: { done() }, restingOn: extra, policy: restPolicy, sourceLocation: sourceLocation)
    }

    /// `settle(until:)` for a condition that reads actor state (an ownership state, a store row): the same events wake
    /// it, except observed changes, and it rests the same way.
    func settle(untilAsync done: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        await settle(observing: done, plain: done, restingOn: [], policy: restPolicy, sourceLocation: sourceLocation)
    }

    /// The most rests one `settle` may pass short of its condition on a counting scene (each fails the parked requests or
    /// passes one deadline) before it fails: a condition that a loop of timers never brings about fails instead of
    /// running the clock forever.
    nonisolated static let restsPerSettle = 20_000

    /// The loop of both waits: `observing` reads the condition while recording what wakes it, `plain` reads it again at
    /// rest; each rest short of the condition is handled by the scene's rest policy.
    private func settle(
        observing: () async -> Bool, plain: () async -> Bool, restingOn extra: Set<String>, policy: SceneRestPolicy, sourceLocation: SourceLocation
    ) async {
        var failedSinceTheClockMoved = false
        for _ in 0..<Self.restsPerSettle {
            guard case .resting(let generation) = await waitForEvents(observing: observing, plain: plain, restingOn: extra) else {
                return
            }
            switch policy {
            case .failsAtRest:
                Issue.record("the scene came to rest before the condition held: \(time.report)", sourceLocation: sourceLocation)
                return
            case .passesDeadlinesAtRest:
                if !failedSinceTheClockMoved, failHeldRequests() > 0 {
                    failedSinceTheClockMoved = true
                } else if let next = time.nextDeadline {
                    failedSinceTheClockMoved = false
                    await time.advance(by: next.after)
                } else if failHeldRequests() == 0 {
                    await wake.wait(since: generation)
                }
            case .waitsForTheTestsClock:
                if failHeldRequests() == 0 {
                    await wake.wait(since: generation)
                }
            }
        }
        Issue.record("the scene rested \(Self.restsPerSettle) times before the condition held: \(time.report)", sourceLocation: sourceLocation)
    }

    /// Runs `operation` (a call into the composition the test awaits, such as a settings backend's read) as a tracked task
    /// of the scene's clock and settles until it returned, so the requests it makes that the counting wire holds fail as
    /// the scene rests and the deadlines it waits for pass, as for any `settle`; its value. A settle that ends short of
    /// the answer (the scene rested, or ran out of rests) has recorded its issue, and the operation is cancelled.
    func settled<Value: Sendable>(
        sourceLocation: SourceLocation = #_sourceLocation, _ operation: @escaping @MainActor () async -> Value
    ) async -> Value {
        let outcome = SceneOutcome<Value>()
        let running: @MainActor () async -> Value = {
            let value = await operation()
            outcome.value = value
            return value
        }
        let task = time.activity.root("test.operation", operation: running)
        await settle(until: { outcome.value != nil }, sourceLocation: sourceLocation)
        if outcome.value == nil {
            task.cancel()
        }
        return await task.value
    }

    /// `settled(_:)` for an operation that throws: its value, or its error rethrown.
    func settled<Value: Sendable>(
        sourceLocation: SourceLocation = #_sourceLocation, throwing operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let outcome: Result<Value, any Error> = await settled(sourceLocation: sourceLocation) {
            do {
                return .success(try await operation())
            } catch {
                return .failure(error)
            }
        }
        return try outcome.get()
    }

    /// Fails the requests the counting wire holds; how many (none on a homeserver scene, whose server holds its requests
    /// for the test).
    private func failHeldRequests() -> Int {
        switch wire {
        case .counting(let transport): transport.failParked()
        case .homeserver: 0
        }
    }

    /// Settles until `done` holds, and each time the scene comes to rest before, moves the clock exactly to its next
    /// deadline (the earliest sleeper's) and settles again: a run whose own pauses sleep on the scene's clock (a
    /// benchmark driver's pacing) runs to its end in clock time, timers firing in deadline order as they would. At most
    /// `deadlines` deadlines are passed; a run that needs more, or a rest with no sleeper left, fails there.
    func run(until done: () -> Bool, passingAtMost deadlines: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0...deadlines {
            guard case .resting = await waitForEvents(observing: { observing(done) }, plain: { done() }, restingOn: []) else {
                return
            }
            guard let next = time.nextDeadline else {
                Issue.record("the scene came to rest with no sleeper left: \(time.report)", sourceLocation: sourceLocation)
                return
            }
            await time.advance(by: next.after)
        }
        Issue.record("the run needed more than \(deadlines) deadlines: \(time.report)", sourceLocation: sourceLocation)
    }

    /// Waits for events until the condition holds (`.held`), the scene is at rest with it false and nothing pending
    /// (`.resting`), or the test is cancelled; `observing` reads the condition while recording what wakes it, `plain`
    /// reads it again at rest.
    private func waitForEvents(observing: () async -> Bool, plain: () async -> Bool, restingOn extra: Set<String>) async -> SceneWaitEnd {
        var framed = false
        while !Task.isCancelled {
            let generation = wake.generation
            if await observing() {
                return .held
            }
            if !framed, let source = frames.sources.last, source.running {
                source.refresh()
                framed = true
                continue
            }
            let event = await nextEvent(since: generation, restingOn: extra)
            framed = false
            switch event {
            case .woken:
                continue
            case .cancelled:
                return .cancelled
            case .resting:
                if frames.sources.last?.running == true {
                    continue
                }
                if await plain() {
                    return .held
                }
                if wake.generation != generation || wireAnswersPending {
                    continue
                }
                return .resting(generation: generation)
            }
        }
        return .cancelled
    }

    /// Holds every later read of `account`'s sealing item, as a Keychain that answers late does: the custodian's wait for
    /// it becomes one only the test ends, until `openSealingReads(of:)`.
    func holdSealingReads(of account: AccountKey) {
        keychain.holdReads(of: namespace.sealingKeyItem(account))
        testEndedWaits.insert(Self.keychainLane)
    }

    /// Lets the held reads of `account`'s sealing item answer.
    func openSealingReads(of account: AccountKey) {
        testEndedWaits.remove(Self.keychainLane)
        keychain.openReads(of: namespace.sealingKeyItem(account))
    }

    /// The custodian's wait for a Keychain call on its item's lane.
    nonisolated static let keychainLane = "keychain.lane"

    /// Runs frames until the first frame was drawn.
    ///
    /// The composition records `firstFrame` after the frame that ended the gate, outside any frame, and a window with
    /// nothing else to draw (the sign-in form) asks for no further frame; the milestone wakes the wait.
    func runUntilFirstFrame(sourceLocation: SourceLocation = #_sourceLocation) async {
        await settle(until: { milestones.index(of: "firstFrame") != nil }, sourceLocation: sourceLocation)
    }

    /// Reads `done` while recording what it observed, so a change of any observed model property wakes `settle`.
    private func observing(_ done: () -> Bool) -> Bool {
        let wake = wake
        return withObservationTracking(done) { wake.notify() }
    }

    /// Whether the counting wire still has an answer on its way to the process.
    private var wireAnswersPending: Bool {
        switch wire {
        case .counting(let transport): transport.answersInFlight > 0
        case .homeserver: false
        }
    }

    /// The first of the next wake after `generation` and the composition's rest.
    private func nextEvent(since generation: Int, restingOn extra: Set<String>) async -> SceneEvent {
        let wake = wake
        let activity = time.activity
        let quiet = testEndedWaits.union(extra)
        return await withTaskGroup(of: SceneEvent.self) { group in
            group.addTask {
                await wake.wait(since: generation)
                return .woken
            }
            group.addTask {
                switch await activity.idle(exceptWaitsOn: quiet) {
                case .reached: .resting
                case .cancelled: .cancelled
                }
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
    }

    /// Places a foreign process's lease on `account`'s store: the lock held as `role` holds it (the agent unless the test
    /// names another), never yielded until the test lets it go (`release(_:)`). The app's blocked acquisition waits on
    /// the lock at the same external wait as any acquisition (`store.lock`, which also covers the acquisition's own
    /// SQLite work and so ends by itself in general), so while the holder keeps it the scene is never at rest: a test
    /// moves the clock past the app's waits itself and waits for ownership states through the coordinator's changes.
    func holdLeaseAsForeignProcess(of account: AccountKey, as role: ProcessRole = .agent) async throws -> ForeignLeaseHolder {
        try await ForeignLeaseHolder.hold(StoreLocation(root: paths, account: account), as: role)
    }

    /// Lets a foreign holder's lease go: the app's wait for the lock ends.
    func release(_ holder: ForeignLeaseHolder) {
        holder.release()
    }

    /// The external wait of a lease acquisition (`store.lock`): its `flock` and its SQLite work. A test whose foreign
    /// holder keeps the lock may count it as rest (`settle(restingOn:until:)`) while no other acquisition runs.
    nonisolated static let storeLock = "store.lock"

    /// The probe the process asks before it escalates a yield: it confirms no process, so nothing is ever signalled.
    let probe: RecordedHolderProbe

    /// Quits `composition` and waits for its run to end.
    ///
    /// The quit runs as a tracked task of the scene's clock and the scene settles until the run ended, passing the clock's
    /// deadlines at rest whatever its wire and whoever moves its clock (a loop the teardown waits for may be sleeping on
    /// the clock), so a quit never waits for time the test does not move. A counting wire forgets its scripts first, so no
    /// loop is answered at once again and again while the teardown's deadlines pass.
    func quit(_ composition: AppComposition, run: Task<AppRunEnd, Never>, sourceLocation: SourceLocation = #_sourceLocation) async -> AppRunEnd {
        if case .counting(let transport) = wire {
            transport.forgetScripts()
        }
        let quitting: @MainActor () async -> QuitProgress = { await composition.quit() }
        let asked = time.activity.root("scene.quit", operation: quitting)
        let ended: () -> Bool = { composition.phase == .ended || composition.phase == .failed }
        await settle(observing: { ended() }, plain: { ended() }, restingOn: [], policy: .passesDeadlinesAtRest, sourceLocation: sourceLocation)
        _ = await asked.value
        return await run.value
    }

    /// Records `room` of `account` as the window's last selection in `ui.sqlite`, as an earlier launch left it.
    func select(_ room: RoomId, of account: AccountKey) async throws {
        let state = try await UIStateFile.open(paths, sealing: ShownAccountSealing())
        try await SelectionStore(database: state.database).select(room, of: account)
    }

    /// A signed-in account as login leaves it, its tokens issued through `api`; a guest's (ES 1.4.7, EI 1.36) when
    /// `access` says so, its registry row and its credentials both of that access, as `AccountCreation` writes a guest.
    ///
    /// The root is a clone of the process's template root for `access` and `api` (`SignedInTemplates`), signed in once
    /// by `SignedInTemplates.signIn`; the scene places the template's sealing item in its own Keychain and runs the
    /// custody check, which publishes the key to the scene's custodian for the scene's own writes. A scene signs in one
    /// account.
    func signIn(access: TokenAccess = .member, api: CredentialAPI = .legacy) async throws -> RegisteredAccount {
        guard !signedIn else {
            throw AppSceneError.alreadySignedIn
        }
        signedIn = true
        let template = try await SignedInTemplates.shared.template(access: access, api: api)
        try await template.clone(into: paths.root)
        let account = template.account.key
        keychain.place(namespace.sealingKeyItem(account), bytes: template.sealingItem)
        let custody = StoreCustody(custodian: custodian, host: FixedHost(), bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .background) else {
            throw AppSceneError.custody
        }
        return template.account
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
        try await Self.write(
            asOwnerOf: StoreLocation(root: paths, account: account), sealing: custodian.sealingKey(for: account), projections: projections,
            origin: origin, feed: feed, context: commitContext, body)
    }

    /// Runs `body` in one fenced write of `store` as an earlier owner would have, unsealing with `sealing`, dated by
    /// `context`, and releases the lease.
    nonisolated static func write(
        asOwnerOf store: StoreLocation, sealing: AccountSealingKey, projections: Bool, origin: CommitOrigin = .commandImport(TraceID.random()),
        feed: ChangeFeed = ChangeFeed(), context: CommitContext, _ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void
    ) async throws {
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let registry = projections ? try Self.projections() : .empty
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: sealing, feed: feed)
        do {
            _ = try await writer.write(origin, context: context, body)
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

    /// Waits until `account`'s store holds an intent of `kind`: a `settle` whose condition reads the store, woken also by
    /// every commit `feed` carries (the window's feed, which the relay keeps moving whoever owns the store), so the wait
    /// rests, fails or moves the clock as any `settle` of the scene does instead of waiting for a time limit.
    func waitForIntent(_ kind: String, of account: AccountKey, feed: ChangeFeed, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let pool = try readers(of: account)
        await settle(wokenBy: feed, sourceLocation: sourceLocation) {
            let kinds = try? await pool.read { snapshot throws(StoreFailure) in try snapshot.query(IntentKinds.all, NoBindings()) }.value
            return kinds?.contains(kind) == true
        }
    }

    /// The states (`IntentState` codes) of `account`'s intents of `kind`, in creation order.
    func intentStates(_ kind: String, of account: AccountKey) async throws -> [Int64] {
        try await read(account) { snapshot throws(StoreFailure) in
            try snapshot.query(IntentStatesOfKind.byKind, kind)
        }
    }

    /// Waits until the states of `account`'s intents of `kind` satisfy `done`, as `waitForIntent` waits; returns the
    /// states last read.
    func waitForIntentStates(
        _ kind: String, of account: AccountKey, feed: ChangeFeed, sourceLocation: SourceLocation = #_sourceLocation,
        until done: ([Int64]) -> Bool
    ) async throws -> [Int64] {
        let pool = try readers(of: account)
        var states: [Int64] = []
        await settle(wokenBy: feed, sourceLocation: sourceLocation) {
            states = (try? await pool.read { snapshot throws(StoreFailure) in try snapshot.query(IntentStatesOfKind.byKind, kind) }.value) ?? []
            return done(states)
        }
        return states
    }

    /// `settle(untilAsync:)` woken also by every commit `feed` carries.
    private func settle(wokenBy feed: ChangeFeed, sourceLocation: SourceLocation, until done: () async -> Bool) async {
        let subscription = feed.subscribeToEveryCommit()
        let wake = wake
        let forwarding = Task {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                wake.notify()
            }
        }
        await settle(untilAsync: done, sourceLocation: sourceLocation)
        forwarding.cancel()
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

    /// The context of the scene's own commits, dated by the scene's clock.
    var commitContext: CommitContext {
        let now = time.continuous.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// A commit context for writes a test makes outside a scene's clock, dated at the start of a manual clock nobody
    /// moves.
    nonisolated static var context: CommitContext {
        let now = ManualTimeSource().continuous.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// The value of an operation a scene runs for a test (`AppScene.settled(_:)`), once it returned.
@MainActor
final class SceneOutcome<Value: Sendable> {
    /// The value; none until the operation returned.
    var value: Value?

    /// No value yet.
    init() {}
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
    /// The scene already signed its account in: a scene holds one account.
    case alreadySignedIn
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

/// The bench readings of a scene's scenario run: uptime is the scene's continuous clock, read as the time since its
/// start, and the process's CPU time never moves, so a result's figures are fixed by the clock time the driver's pauses
/// take, never by how fast the machine is (a phase that pauses 300 ms lasts exactly 300 ms).
final class SceneClockReadings: PerfReadings {
    /// The scene's continuous clock.
    private let clock: ManualClock

    /// Readings of `clock`.
    init(_ clock: ManualClock) {
        self.clock = clock
    }

    /// The clock's time since its start.
    func uptime() -> UptimeInstant {
        let offset = clock.now.offset.components
        return UptimeInstant(nanoseconds: UInt64(clamping: offset.seconds) * 1_000_000_000 + UInt64(clamping: offset.attoseconds / 1_000_000_000))
    }

    /// No CPU time.
    func processCPU() -> UInt64 {
        0
    }
}
