import CryptoKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricPlatform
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
import Synchronization
import Testing
import Foundation

/// The app role composed in process over a scratch data root (ES E8: AppKit lays out windows and builds their
/// accessibility trees without showing anything): the production `AppComposition`, `AppProcess`, runtime, stores,
/// launch path and window, over a Keychain in memory, a wire with no network, a presenter that shows nothing,
/// hand-driven frames and windows kept off screen.
///
/// The scene is deterministic (docs/TESTING.md 2): one `ManualTimeSource` (`time`) drives the process (`AppSystem`), its
/// custodian, its window's instant clock and the scene's own commits, so no timer of the app fires unless the test moves
/// the clock; the wire is the held wire (`HeldTransport`, answers scripted per path) or an in-process homeserver
/// (`MemoryHomeserver`), and either holds every request until the test answers it, so nothing fails by itself; and
/// `settle(until:)` waits for events (a frame asked for, a milestone, a request leaving or answered, an observed model
/// change, the composition coming to rest) and fails at once when the composition is at rest and the condition still
/// does not hold. Every wait of a test that may not come goes through the scene (`settle`, `settled(_:)`,
/// `waitForSleeper(ahead:)`, `committed(feed:_:)`, and the wire's and milestones' waits, which the scene runs), so a
/// wrong condition fails at rest instead of at the runner's watchdog.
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
    /// The folder whose `Fabric/<pid>/` holds the process's decrypted media and upload plaintext: a scratch folder of
    /// the scene, never the system's temporary folder (BB 1.7).
    let temporary: TemporaryPlaintextRoot
    /// Every folder the process listed under `temporary`, through its listing seam.
    let listings: TemporaryListings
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
    /// The Share submenu's stand-in: it records each shared file and opens nothing.
    let sharing = StandInSharing()
    /// The browser and the apps links and files open in: recorded, nothing opens.
    let links = StandInLinks()
    /// Where the window's sheets begin, held as AppKit holds them without the window server (`QueuedSheets`): a question
    /// `prompts` holds open begins its stand-in alert here once a test sets `prompts.sheets`.
    let sheets = QueuedSheets()
    /// The window's own settings.
    let preferences = MemoryWindowPreferences()
    /// The call media engine.
    let callMedia = ScriptedCallMedia()
    /// The System Settings panes the window asked for.
    let systemSettings = RecordedSettingsPanes()
    /// What the window announced to VoiceOver.
    let announcements = RecordedAnnouncements()
    /// Whether VoiceOver runs as the window's announcements see it: running unless the test turns it off.
    let screenReader = SceneScreenReader()
    /// The alert sounds the window would have played, recorded instead of played.
    let sounds = SilentAlertSounds()
    /// The cameras, capture permissions and verification camera the window reads: a fixed Mac of the scene's, never the
    /// one the test runs on.
    let capture = SceneCapture()
    /// Whether Fabric counts as the active application: active unless a test makes it otherwise (DESIGN.md 3.25.3).
    let activity = ActiveApplication()
    /// The Mac's time zone as the scene sets it (Berlin until a test moves it) and the center its changes are posted to.
    let macZone = HandTimeZone(AppScene.berlin)
    /// The operating-system parts.
    let system: AppSystem
    /// The AppKit parts; a test may change one before the composition is made (`activityLinesOffered`).
    var parts: InterfaceParts
    /// Where the scene's window hears of menu tracking (`InterfaceParts.menuTracking`): a center of the scene's own, since
    /// the interface tests run many scenes in one process side by side, and on the default center every scene's window
    /// would register, and end, the menus another scene's test opens.
    let menuTracking: NotificationCenter
    /// The external waits that only the test ends (`Activity.quiescent(waitingOnlyOn:)`): while the composition waits on
    /// nothing else, it is at rest. Requests a wire holds (`net.exchange`) are among them, and so are a lease acquisition
    /// blocked on another holder (`store.lockHolder`) while a test's foreign holder keeps the lock
    /// (`holdLeaseAsForeignProcess(of:as:)`) and the Keychain lane while the test holds the sealing reads
    /// (`holdSealingReads(of:)`).
    private(set) var testEndedWaits: Set<String>
    /// How often a wait of the scene parked for its next event (a milestone, a request, a frame, rest): a test that runs a
    /// wait in a task of its own learns from it that the wait parked instead of returning.
    let parkedWaits = CountWaiters()
    /// The exchanges the process's coordinator has on the wire (`net.inFlight` of `system.census`).
    private let inFlight: LiveCounter
    /// The requests the scene's wire holds unanswered now: the held wire's held requests, or those the homeserver
    /// received and has not answered back.
    private let heldByWire: @Sendable () -> Int
    /// The wire's request count when each milestone was recorded, in milestone order.
    let requestsAtMilestones = RequestsAtMilestones()
    /// The SQLite statements the process ran since `launch(_:)` began, by SQL text with their runs and steps (the census's
    /// `sqlite.runs` tally), when each milestone was recorded, so a test reads the statements a launch ran before its
    /// first frame (ES-B1, CR-W13-145).
    let statementRunsAtMilestones = StatementRunsAtMilestones()
    /// Whether `signIn()` already placed the account (a scene signs in one account).
    private var signedIn = false

    /// A scene over a new scratch root whose accounts register `migrations`, posting through `presenter`, its process
    /// on the clocks of `time` (a test that keeps its own handle passes its source; otherwise the scene makes one; only
    /// the test moves it) with the backoff jitter `syncJitter` of its sync and intent engines (fixed jitter makes a delay
    /// the test drives exact), sending through `wire` (the held wire unless the test answers as a homeserver), observing
    /// the operating system's events from
    /// `systemEvents` (none unless a test changes the network path), reading positions for location messages from
    /// `location` (none unless a test sends one). The process reaches the wire through what `handOff` makes of it: the
    /// wire itself, unless a test of the rest rule puts a gate of its own in between, which stands for a hand-off
    /// FabricNet's activity does not track. The window and the input idle source read their attention facts through
    /// `attention`: as observed (input always recent) unless a test gives a test copy's stand-in. The runtime's sweep of
    /// ended processes' decrypted files starts at once unless a test holds it with `plaintextSweep`.
    init(
        migrations: DataMigrationSet = .current, presenter: any NotificationPresenter = QuietPresenter(), time: ManualTimeSource? = nil,
        syncJitter: SyncJitter = .none, wire: SceneWireChoice = .held, systemEvents: any SystemEvents = NoSystemEvents(),
        location: any LocationSource = FixedLocationSource(.refused(.restricted)), registration: RegistrationSetup = .skipped,
        handOff: @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }, attention: AttentionReading = .observed,
        plaintextSweep: PlaintextSweepStart = .atLaunch, search: MessageSearchEngines = MessageSearchEngines(choice: .blindIndex)
    ) throws {
        let wake = WakeSignal()
        let probe = RecordedHolderProbe()
        self.wake = wake
        self.probe = probe
        let root = try TestScratch.newFolder(named: "app-root")
        paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        let listings = TemporaryListings()
        self.listings = listings
        let temporary = TemporaryPlaintextRoot(
            url: try TestScratch.newFolder(named: "app-temporary"),
            listing: DirectoryListing { folder in
                listings.record(folder)
                return DirectoryListing.system.names(folder)
            })
        self.temporary = temporary
        namespace = KeychainNamespace.testRun("w121-\(UUID().uuidString.prefix(8))")
        patience = time == nil ? Self.restPatience : Self.restPatienceOnTheTestsClock
        let time = time ?? ManualTimeSource()
        self.time = time
        custodian = KeyCustodian(backend: keychain, namespace: namespace, time: time.timeSource)
        exportFile = try TestScratch.newFolder(named: "export").appending(path: "fabric-logs.txt")
        let waiter = SceneWaiter()
        milestones = RecordedMilestones(wake: wake, waiter: waiter)
        frames = HandFrames(wake: wake)
        let transport: any HTTPTransport
        switch wire {
        case .held:
            let held = HeldTransport(wake: wake, waiter: waiter)
            Self.backgroundAnswers.forEach { $0.script(on: held) }
            self.wire = .held(held)
            transport = held
            heldByWire = { held.heldCount }
        case .homeserver:
            let server = MemoryHomeserver(time: ManualTimeSource())
            self.wire = .homeserver(server)
            let homeserver = SceneHomeserverWire(server: server, wake: wake)
            transport = homeserver
            heldByWire = { homeserver.heldByServer }
        }
        testEndedWaits = Self.answeredByScriptedDoubles.union([SceneHomeserverWire.parkedExchange])
        var system = AppSystem(
            paths: paths, namespace: namespace, keychain: keychain, transport: handOff(transport), presenter: presenter,
            platformSignals: LocalOnlySignals(), systemEvents: systemEvents, inputIdle: attention.inputIdle(observed: RecentInput()), host: FixedHost(),
            build: BuildStamp(bytes: [1, 2, 1]), probe: probe, registration: registration, migrations: migrations, time: time.timeSource,
            syncJitter: syncJitter, location: location, temporary: temporary)
        system.plaintextSweep = plaintextSweep
        system.search = search
        self.system = system
        inFlight = system.census.counter(CensusName("net.inFlight"))
        let menuTracking = NotificationCenter()
        self.menuTracking = menuTracking
        parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: milestones, time: time.timeSource, clock: TimeSourceInstantClock(time.timeSource), locale: Locale(identifier: "en_US_POSIX"),
            webSessions: browser, prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts, appActivity: activity, poster: announcements, screenReader: screenReader, sounds: sounds, capture: capture.parts, sheets: sheets,
            menuTracking: menuTracking, attention: attention, links: links, sharing: sharing)
        let counted = self.wire
        let requests = requestsAtMilestones
        let statements = statementRunsAtMilestones
        let runs = system.census.tally(CensusName("sqlite.runs"))
        milestones.observe { milestone in
            let count: Int =
                switch counted {
                case .held(let transport): transport.count
                case .homeserver(let server): HTTPMethod.allCases.reduce(0) { $0 + server.count(matching: RequestPattern($1, pathPrefix: "/")) }
                }
            requests.record(milestone.kind, requests: count)
            statements.record(milestone.kind, statements: runs.reading)
        }
        waiter.scene = self
        announcements.clock = parts.clock
    }

    /// What the scene's server answers, the same in every held-wire scene, to the requests the account's owner, its
    /// window and the sign-in make in the background, which a test does not answer unless it is about them.
    ///
    /// The owner's first outbound steps are answered as a server with nothing stored for this device answers them: the
    /// identity gate's rollback marker is account data the server keeps, absent until the gate writes it and then what
    /// the last write stored, so the gate's read-back shows its write and it confirms the store, and outbound work may
    /// go out (EI 1.7); the device list the gate reads beside it names both devices the scene's accounts sign in with
    /// (`APPROLEDEV`, `APPROLEDEV2`), as a server lists the user's devices, so no write drops the other account's key;
    /// the device's key upload is taken. Everything else in the background is answered `503`, a server
    /// temporarily unavailable for it: the server facts refresh (`/versions`, `/capabilities`, `/media/config`,
    /// `/auth_metadata`), the key backup's version, the own-key query, the joined rooms a skeleton is checked against,
    /// profiles, the presence a one-to-one conversation reads when shown, TURN credentials, the login flows and contact
    /// list Settings read, the sign-in page's password-reset and registration probes (DESIGN 3.22), and the server's
    /// support contacts a restriction's banner offers. The work that
    /// asked backs off on the scene's clock or carries on without the answer, as it does while the server is down, and
    /// nothing reads the network as gone. A test that is about one of them scripts its own answer, which replaces this
    /// one; every other request is held until the test answers it.
    nonisolated static let backgroundAnswers: [SceneAnswer] = [
        .accountData(.read, prefix: rollbackMarkerPrefix), .accountData(.write, prefix: rollbackMarkerPrefix),
        SceneAnswer(.get, path: "/_matrix/client/v3/devices", status: 200, body: #"{"devices":[{"device_id":"APPROLEDEV"},{"device_id":"APPROLEDEV2"}]}"#),
        SceneAnswer(.post, path: "/_matrix/client/v3/keys/upload", status: 200, body: #"{"one_time_key_counts":{"signed_curve25519":50}}"#),
        .unavailable(.get, path: "/_matrix/client/versions"), .unavailable(.get, path: "/_matrix/client/v3/capabilities"),
        .unavailable(.get, path: "/_matrix/client/v1/media/config"), .unavailable(.get, path: "/_matrix/client/v1/auth_metadata"),
        .unavailable(.get, path: "/_matrix/client/v3/room_keys/version"), .unavailable(.post, path: "/_matrix/client/v3/keys/query"),
        .unavailable(.get, path: "/_matrix/client/v3/joined_rooms"), .unavailable(.get, prefix: "/_matrix/client/v3/profile/"),
        .unavailable(.get, prefix: "/_matrix/client/v3/presence/"),
        .unavailable(.get, path: "/_matrix/client/v3/voip/turnServer"), .unavailable(.post, path: "/_matrix/client/v3/account/password"),
        .unavailable(.post, path: "/_matrix/client/v3/register"), .unavailable(.get, path: "/_matrix/client/v3/login"),
        .unavailable(.get, path: "/_matrix/client/v3/account/3pid"), .unavailable(.get, path: "/.well-known/matrix/support"),
    ]

    /// The path of the account's one rollback-marker document (`app.fabric.rollback_markers`), which every device's
    /// marker request reads or writes.
    nonisolated static let rollbackMarkerPrefix = "/_matrix/client/v3/user/\(me.rawValue)/account_data/app.fabric.rollback_markers"

    /// The external waits the scene's scripted doubles end only when the test acts: the quit decision and the
    /// authentication stages the window's sheets wait for, the browser sheet, and the Mac's time-zone changes.
    nonisolated static let answeredByScriptedDoubles: Set<String> = [
        "app.quitDecision", "ui.uiaStage", "ui.webAuthentication", "settings.systemTimeZone",
    ]

    /// The held wire; a scene answering as a homeserver has none, and asking for it is a mistake in the test.
    nonisolated var transport: HeldTransport {
        guard case .held(let transport) = wire else {
            preconditionFailure("this scene answers as a homeserver: use `server`")
        }
        return transport
    }

    /// The in-process homeserver; a counting scene has none, and asking for it is a mistake in the test.
    nonisolated var server: MemoryHomeserver {
        guard case .homeserver(let server) = wire else {
            preconditionFailure("this scene runs the held wire: use `transport`")
        }
        return server
    }

    /// A composition of the scene, starting `signIn` by itself when no account exists.
    func composition(signIn: SuiteSignInChoice = .none) -> AppComposition {
        var parts = parts
        parts.runningTheme = RunningTheme()
        return AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: signIn)
    }

    /// A composition of the scene whose milestones go to `recording` (one launch of several).
    func composition(recording: any LaunchRecording, signIn: SuiteSignInChoice = .none) -> AppComposition {
        let parts = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: recording, time: parts.time, clock: parts.clock, locale: Locale(identifier: "en_US_POSIX"), webSessions: browser,
            prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts, poster: announcements, screenReader: screenReader, sounds: sounds, capture: capture.parts, sheets: sheets,
            menuTracking: menuTracking, links: links, sharing: sharing)
        var own = parts
        own.runningTheme = RunningTheme()
        return AppComposition(parts: own, interval: Signposts.begin(.launchFirstFrame), signIn: signIn)
    }

    /// A composition driving `scenario` at `pacing` over refreshes timed by a meter of the scene's frames, which dates
    /// them at `pace`, writing its result into `root`; the driver's pauses sleep on the scene's clock.
    func composition(scenario: PerfScenarioName, root: URL, pacing: PerfScenarioPacing, pace: RefreshPace) -> ScenarioLaunch {
        let meter = FrameMeter(base: frames, pace: pace)
        let parts = InterfaceParts(
            frames: meter, presentation: .offscreen(SurfaceRecorder()), exporter: exports, chooser: ChosenFile(url: exportFile), activator: activations,
            recording: milestones, time: parts.time, clock: parts.clock, locale: Locale(identifier: "en_US_POSIX"), webSessions: browser,
            prompts: prompts, preferences: preferences, calls: callMedia, systemSettings: systemSettings,
            timeZone: macZone.parts, poster: announcements, screenReader: screenReader, sounds: sounds, capture: capture.parts, sheets: sheets,
            menuTracking: menuTracking, links: links, sharing: sharing)
        let recording = PerfScenarioRecording(base: milestones, name: scenario.rawValue, root: root) {}
        let composition = AppComposition(
            parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none,
            scenario: .drive(scenario, recording: recording, meter: meter, pacing: pacing, readings: SceneClockReadings(time.continuous)))
        return ScenarioLaunch(composition: composition, recording: recording, meter: meter)
    }

    /// Opens the stores alongside the launch window and starts the composition's run as a tracked task of
    /// the scene's clock, so the scene sees the launch's work as the composition's. The census's `sqlite.runs` tally
    /// starts recording first, so each milestone reads the statements the launch ran before it.
    func launch(_ composition: AppComposition) -> Task<AppRunEnd, Never> {
        system.census.tally(CensusName("sqlite.runs")).start()
        composition.prepareStores(system)
        composition.prepareWindow()
        let system = system
        let run: @MainActor () async -> AppRunEnd = { await composition.run(system) }
        return time.activity.root("scene.run", operation: run)
    }

    /// Waits for the next event until `done` holds, running one of the window's frames after each event while the
    /// scheduler wants one (one frame per event, so a client that asks for a frame at every frame never keeps the main
    /// actor from the work it waits for). The events are a frame asked for, a milestone, a request leaving or answered,
    /// a change of a model `done` read (Observation), and the composition coming to rest: no tracked task busy and every
    /// external wait one only the test ends (a request the wire holds, a lease a foreign holder keeps).
    ///
    /// At rest the composition's own short timers run: while the clock's next deadline lies within the scene's
    /// `patience` of the time this wait already passed (a second on the scene's own clock, half a second on a clock the
    /// test moves), the scene moves the clock to it and waits again, so a trailing-edge window (the commit signal's
    /// 100 ms) or a short poll that is part of how the composition reaches rest takes its course.
    /// At rest with `done` false and no deadline that near, nothing more happens without the test, so the wait fails
    /// there, at once, with the clock's report; a backoff, a timeout or a schedule is the test's to advance.
    func settle(until done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        await settle(observing: { observing(done) }, plain: { done() }, sourceLocation: sourceLocation)
    }

    /// `settle(until:)` for a condition that reads actor state (an ownership state, a store row): the same events wake
    /// it, except observed changes, and it rests and fails the same way.
    func settle(untilAsync done: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        await settle(observing: done, plain: done, sourceLocation: sourceLocation)
    }

    /// The most clock time one wait lets pass at rest on a clock the scene made: the composition's trailing-edge windows,
    /// short polls and sync's one-second non-advancing guard, never a backoff or a deadline a test is about.
    nonisolated static let restPatience = Duration.seconds(1)

    /// The most clock time one wait lets pass at rest on a clock the test passed in and moves itself: the trailing-edge
    /// windows and short polls only, so a delay the test drives (sync's guard, a backoff) waits for the test's advance.
    nonisolated static let restPatienceOnTheTestsClock = Duration.milliseconds(500)

    /// The rest patience of this scene's waits: `restPatience` on a clock the scene made, `restPatienceOnTheTestsClock`
    /// on one the test passed in.
    let patience: Duration

    /// The most deadlines one wait passes at rest before it fails: a timer that keeps re-arming at once never lets the
    /// clock reach the patience.
    nonisolated static let restDeadlines = 1_000

    /// The most frames one `settle` runs in a row while the composition is otherwise at rest: a client that asks for a
    /// frame at every frame (a layout that never completes, an animation on a clock that does not move) fails the wait
    /// there instead of running frames until the runner's watchdog.
    nonisolated static let restFrames = 1_000

    /// The most frames a `run(until:passingAtMost:)` runs in a row at rest: a run driven by frames (a scroll run's
    /// refreshes) runs many, and one that never ends still fails rather than runs forever.
    nonisolated static let runFrames = 100_000

    /// `settle(until:)` that records nothing: how the wait ended, for the tests of the wait itself, which look at a wait
    /// that fails without recording an issue of their own (a recorded known issue would end a `--repeat-until fail`
    /// run after its first repetition).
    func settleEnding(until done: () -> Bool) async -> SceneSettleEnd {
        await settleEnding(observing: { observing(done) }, plain: { done() })
    }

    /// `settleEnding(until:)` for a condition that reads actor state (an ownership state, a store row): the same events
    /// wake it, except observed changes, and it ends the same ways, recording nothing.
    func settleEnding(untilAsync done: () async -> Bool) async -> SceneSettleEnd {
        await settleEnding(observing: done, plain: done)
    }

    /// Settles until the composition is at rest with no deadline within the patience, recording nothing: how the wait
    /// ended (`resting` once it is at rest). For a test that starts something only once everything the launch started
    /// has parked or ended, so what it starts next runs alone (a migration chunk that holds the writer, which a task
    /// still on its way to the writer would wait behind without ever parking).
    func rest() async -> SceneSettleEnd {
        await settleEnding(until: { false })
    }

    /// The issue a wait that ended at `end` records, read now: none for a wait whose condition held or whose test was
    /// cancelled.
    func failure(of end: SceneSettleEnd) -> String? {
        switch end {
        case .held, .cancelled:
            nil
        case .framingAtRest(let frames):
            "the scene ran \(frames) frames at rest before the condition held: \(restReport)"
        case .resting:
            "the scene came to rest before the condition held: \(restReport)"
        case .passedDeadlines(let deadlines):
            "the scene passed \(deadlines) deadlines at rest before the condition held: \(restReport)"
        case .exchangesUnmatched(let exchanges):
            "the scene came to rest with \(exchanges): a request between FabricNet and the wire that no tracked task waits for: \(restReport)"
        }
    }

    /// Both waits: the loop's end, its issue recorded at `sourceLocation` when it failed.
    private func settle(observing: () async -> Bool, plain: () async -> Bool, sourceLocation: SourceLocation) async {
        let end = await settleEnding(observing: observing, plain: plain)
        if let failure = failure(of: end) {
            Issue.record(Comment(rawValue: failure), sourceLocation: sourceLocation)
        }
    }

    /// The loop of both waits: `observing` reads the condition while recording what wakes it, `plain` reads it again at
    /// rest; each rest short of the condition passes the next deadline within the patience or ends the wait failed.
    private func settleEnding(observing: () async -> Bool, plain: () async -> Bool) async -> SceneSettleEnd {
        var passed = Duration.zero
        for _ in 0...Self.restDeadlines {
            switch await waitForEvents(observing: observing, plain: plain, framesAtRest: Self.restFrames) {
            case .held:
                return .held
            case .cancelled:
                return .cancelled
            case .framingAtRest(let frames):
                return .framingAtRest(frames: frames)
            case .exchangesUnmatched(let exchanges):
                return .exchangesUnmatched(exchanges)
            case .resting:
                break
            }
            guard let next = time.nextDeadline, passed + next.after <= patience else {
                return .resting
            }
            passed += next.after
            await time.advance(by: next.after)
        }
        return .passedDeadlines(Self.restDeadlines)
    }

    /// Runs `operation` (a call into the composition the test awaits, such as a settings backend's read) as a tracked task
    /// of the scene's clock and settles until it returned, so an operation that waits for a request nobody answers fails
    /// at rest like any `settle`; its value. A settle that ends short of the answer has recorded its issue, and the
    /// operation is cancelled and awaited, so it must end on cancellation (the composer's, completion's and typing
    /// hooks do, CR-W13-152); a call that ignores cancellation goes through `begin(_:_:)` and `result(of:)` instead.
    @discardableResult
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

    /// Settles until a sleeper is parked whose deadline lies exactly `lead` after its clock's current instant: each delay
    /// of the code under test is a sleeper of its own lead (sync's first backoff with fixed jitter is one 2 s ahead), so a
    /// test moves the clock only after that code went to sleep, and a delay that never comes fails at rest.
    func waitForSleeper(ahead lead: Duration, sourceLocation: SourceLocation = #_sourceLocation) async {
        let time = time
        await settle(until: { time.hasSleeper(ahead: lead) }, sourceLocation: sourceLocation)
    }

    /// Settles until the tracked task labelled `label` sleeps and returns how far ahead of its clock's current instant
    /// it is due; `nil`, with the issue recorded, when the scene comes to rest first. For a delay the code under test
    /// measures from an instant the test does not see (a loop's deadline set as the loop started): the test moves the
    /// clock to that deadline, not by the delay from where the clock stands now, which the waits since may have moved by
    /// the short timers they let run at rest.
    func waitForSleeper(labelled label: String, sourceLocation: SourceLocation = #_sourceLocation) async -> Duration? {
        let time = time
        await settle(until: { time.lead(ofSleeperLabelled: label) != nil }, sourceLocation: sourceLocation)
        return time.lead(ofSleeperLabelled: label)
    }

    /// The first value `read` gives (nil: not yet), read now, at every commit of `feed` and at rest; `nil`, with the
    /// issue recorded, when the scene comes to rest without one. The scene-driven form of `CommitWait.until(feed:_:)`.
    func committed<Value: Sendable>(
        feed: ChangeFeed, sourceLocation: SourceLocation = #_sourceLocation, _ read: () async -> Value?
    ) async -> Value? {
        var value: Value?
        await settle(wokenBy: feed, sourceLocation: sourceLocation) {
            value = await read()
            return value != nil
        }
        return value
    }

    /// Waits for events until the condition holds (`.held`), the scene is at rest with it false and nothing pending
    /// (`.resting`), or the test is cancelled; `observing` reads the condition while recording what wakes it, `plain`
    /// reads it again at rest. Rest needs the rest rule too (CR-W13-168): every exchange FabricNet has on the wire is a
    /// request the wire holds, and the other way round; a rest that finds them differ ends the wait
    /// (`.exchangesUnmatched`) instead of resting or letting the clock move past a request still on its way.
    private func waitForEvents(observing: () async -> Bool, plain: () async -> Bool, framesAtRest limit: Int) async -> SceneWaitEnd {
        var framed = false
        var framesAtRest = 0
        while !Task.isCancelled {
            let generation = wake.generation
            if await observing() {
                return .held
            }
            if !framed, let source = frames.sources.last, source.running {
                await refresh(source)
                framed = true
                continue
            }
            let event = await nextEvent(since: generation)
            framed = false
            switch event {
            case .woken:
                continue
            case .cancelled:
                return .cancelled
            case .resting:
                if frames.sources.last?.running == true {
                    framesAtRest += 1
                    guard framesAtRest <= limit else {
                        return .framingAtRest(frames: limit)
                    }
                    continue
                }
                if await plain() {
                    return .held
                }
                if wake.generation != generation || wireAnswersPending {
                    continue
                }
                guard await mainActorWorkEnded(since: generation) else {
                    continue
                }
                if await plain() {
                    return .held
                }
                let exchanges = self.exchanges
                guard case .matched = exchanges.match else {
                    return .exchangesUnmatched(exchanges)
                }
                return .resting
            }
        }
        return .cancelled
    }

    /// The process's exchanges now: what its coordinator has on the wire and how many requests the wire holds.
    var exchanges: SceneExchanges {
        SceneExchanges(onTheWire: inFlight.current, heldByWire: heldByWire())
    }

    /// Settles until `done` holds, and each time the scene comes to rest before, moves the clock exactly to its next
    /// deadline (the earliest sleeper's) and settles again: a run whose own pauses sleep on the scene's clock (a
    /// benchmark driver's pacing) runs to its end in clock time, timers firing in deadline order as they would. At most
    /// `deadlines` deadlines are passed; a run that needs more, or a rest with no sleeper left, fails there.
    func run(until done: () -> Bool, passingAtMost deadlines: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0...deadlines {
            switch await waitForEvents(observing: { observing(done) }, plain: { done() }, framesAtRest: Self.runFrames) {
            case .held, .cancelled:
                return
            case .framingAtRest(let frames):
                Issue.record("the run ran \(frames) frames at rest before it ended: \(restReport)", sourceLocation: sourceLocation)
                return
            case .exchangesUnmatched(let exchanges):
                Issue.record("the run came to rest with \(exchanges): \(restReport)", sourceLocation: sourceLocation)
                return
            case .resting:
                break
            }
            guard let next = time.nextDeadline else {
                Issue.record("the scene came to rest with no sleeper left: \(restReport)", sourceLocation: sourceLocation)
                return
            }
            await time.advance(by: next.after)
        }
        Issue.record("the run needed more than \(deadlines) deadlines: \(time.report)", sourceLocation: sourceLocation)
    }

    /// Counts the external wait `source` as one only the test ends from now on: a double of the test that parks the
    /// composition's task there (a held migration chunk) leaves the scene at rest while it holds.
    func waitEndedOnlyByTheTest(_ source: String) {
        testEndedWaits.insert(source)
    }

    /// Runs one refresh of `source` as a tracked task of the scene's clock, as a display link's callback runs inside the
    /// app: what a frame starts (a form the sign-in surface builds at its frame, its model's tasks) belongs to the
    /// composition's activity, so the scene's rest waits for it, rather than to the test's own untracked task.
    private func refresh(_ source: HandFrameSource) async {
        let frame: @MainActor () async -> Void = { source.refresh() }
        await time.activity.root("scene.frame", operation: frame).value
    }

    /// Whether the work already queued on the main actor when the composition came to rest ran without moving anything:
    /// a hop to the end of the main queue lets every block and plain main-actor task queued before it run (an AppKit
    /// callback, a follower a model queued outside a tracked task), and the rest stands only when, after the hop, no
    /// tracked task is busy, the activity did not pass through another quiescence and nothing woke the scene. Each hop
    /// either finds that or lets the waits start over, so the drain ends with the queue; it never waits for time.
    private func mainActorWorkEnded(since generation: Int) async -> Bool {
        let before = time.activity.snapshot
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
        let after = time.activity.snapshot
        return wake.generation == generation && after?.busy == 0 && after?.quiescences == before?.quiescences && !wireAnswersPending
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

    /// What the scene waits for at rest: the clock's report and the requests the wire holds.
    var restReport: String {
        switch wire {
        case .held(let transport): "\(time.report)\n   held requests: \(transport.heldKeys)"
        case .homeserver: "\(time.report)"
        }
    }

    /// Whether the held wire still has an answer on its way to the process.
    private var wireAnswersPending: Bool {
        switch wire {
        case .held(let transport): transport.answersInFlight > 0
        case .homeserver: false
        }
    }

    /// The first of the next wake after `generation` and the composition's rest.
    private func nextEvent(since generation: Int) async -> SceneEvent {
        _ = parkedWaits.increment()
        let wake = wake
        let activity = time.activity
        let quiet = testEndedWaits
        return await withTaskGroup(of: SceneEvent.self) { group in
            group.addTask {
                await wake.wait(since: generation)
                return .woken
            }
            group.addTask {
                switch await activity.quiescent(waitingOnlyOn: quiet) {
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
    /// names another), never yielded until the test lets it go (`release(_:)`). The app's acquisition, blocked on the
    /// holder (`store.lockHolder`), is then a wait only the test ends, so the scene rests while it waits.
    func holdLeaseAsForeignProcess(of account: AccountKey, as role: ProcessRole = .agent) async throws -> ForeignLeaseHolder {
        let holder = try await ForeignLeaseHolder.hold(StoreLocation(root: paths, account: account), as: role)
        testEndedWaits.insert(FileLeaseAcquirer.holderWaitSource)
        return holder
    }

    /// Lets a foreign holder's lease go: the app's wait for the lock ends by itself from now on.
    func release(_ holder: ForeignLeaseHolder) {
        testEndedWaits.remove(FileLeaseAcquirer.holderWaitSource)
        holder.release()
    }


    /// The probe the process asks before it escalates a yield: it confirms no process, so nothing is ever signalled.
    let probe: RecordedHolderProbe

    /// Quits `composition` and waits for its run to end.
    ///
    /// The quit runs as a tracked task of the scene's clock and the scene settles until the run ended. Teardown waits on
    /// the clock (the final pass's bound), so at each rest short of the end the scene moves the clock to its next
    /// deadline, as a machine that waits would; a rest with no sleeper left and the run not ended fails there.
    func quit(_ composition: AppComposition, run: Task<AppRunEnd, Never>, sourceLocation: SourceLocation = #_sourceLocation) async -> AppRunEnd {
        let quitting: @MainActor () async -> QuitProgress = { await composition.quit() }
        let asked = time.activity.root("scene.quit", operation: quitting)
        let ended: () -> Bool = { composition.phase == .ended || composition.phase == .failed }
        await self.run(until: ended, passingAtMost: Self.teardownDeadlines, sourceLocation: sourceLocation)
        _ = await asked.value
        return await run.value
    }

    /// The most deadlines a quit passes before it fails: the teardown's own bounds are a handful, and a loop of timers
    /// that keeps the run from ending fails instead of moving the clock forever.
    nonisolated static let teardownDeadlines = 1_000

    /// Records `room` of `account` as the window's last selection in `ui.sqlite`, as an earlier launch left it.
    func select(_ room: RoomId, of account: AccountKey) async throws {
        let state = try await UIStateFile.open(paths)
        try await SelectionStore(database: state.database).select(room, of: account)
    }

    /// A signed-in account as login leaves it, its tokens issued through `api`; a guest's (ES 1.4.7, EI 1.36) when
    /// `access` says so, its registry row and its credentials both of that access, as `AccountCreation` writes a guest.
    ///
    /// The root is a clone of the process's template root for `access` and `api` (`SignedInTemplates`), signed in once
    /// by `SignedInTemplates.signIn`; the scene places the template's sealing item in its own Keychain and runs the
    /// custody check, which publishes the key to the scene's custodian for the scene's own writes. A scene signs in one
    /// account.
    func signIn(access: TokenAccess = .member, api: CredentialAPI = .legacy, refresh: RefreshTokenGrant = .notIssued) async throws -> RegisteredAccount {
        guard !signedIn else {
            throw AppSceneError.alreadySignedIn
        }
        signedIn = true
        let template = try await SignedInTemplates.shared.template(access: access, api: api, refresh: refresh)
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
        try await invite(to: room, stripped: stripped, in: account)
    }

    /// Stores an invite of the account to `room` whose stripped state is exactly `stripped` (JSON texts, the account's
    /// own member event among them, its sender the inviter), as a sync's `invite` section leaves it.
    func invite(to room: RoomId, stripped: [String], in account: AccountKey) async throws {
        let events = try stripped.map { text in Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root) }
        let delta = RoomDelta(
            room: room, section: .invite(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Stores the account's request to join `room` as a sync's `knock` section leaves it: stripped state holding the
    /// room's join rule `knock` and the account's own member event `knock`.
    func knock(on room: RoomId, in account: AccountKey) async throws {
        let stripped = [
            #"{"type":"m.room.join_rules","state_key":"","sender":"@alice:fabric.test","content":{"join_rule":"knock"}}"#,
            #"{"type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"\#(Self.me.rawValue)","content":{"membership":"knock"}}"#,
        ]
        let events = try stripped.map { text in Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root) }
        let delta = RoomDelta(
            room: room, section: .knock(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Ends the account's membership of `room` as a sync's `leave` section does: the room's state gains `state`
    /// (`(type, content)` pairs sent by Alice) and the account's own member event `leave`, sent by `sender` with `reason`,
    /// its `unsigned.prev_content` naming the membership `previous` it replaced when given (a refused request to join is
    /// a leave over a `knock`).
    func leave(
        _ room: RoomId, sender: UserId, reason: String?, state: [SceneState] = [], over previous: String? = nil, in account: AccountKey
    ) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        var events: [Decoded<TimelineEvent>] = []
        for (index, extra) in state.enumerated() {
            events.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-left-state\#(index)","type":"\#(extra.type)","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000200000,"content":\#(extra.content)}"#,
                    in: room))
        }
        let reasonMember = reason.map { #","reason":"\#($0)""# } ?? ""
        let unsigned = previous.map { #","unsigned":{"prev_content":{"membership":"\#($0)"}}"# } ?? ""
        events.append(
            try Self.event(
                #"{"event_id":"$\#(local)-leave","type":"m.room.member","state_key":"\#(Self.me.rawValue)","sender":"\#(sender.rawValue)","origin_server_ts":1700000300000,"content":{"membership":"leave"\#(reasonMember)}\#(unsigned)}"#,
                in: room))
        let delta = RoomDelta(
            room: room, section: .leave, state: .after(StateBlock(events: events), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Gives `user`'s member event in the joined `room` the display name `name`, and the photo `avatar` (an `mxc:` URI)
    /// when given, as a sync's `join` section does.
    func name(_ user: UserId, _ name: String, avatar: String? = nil, in room: RoomId, of account: AccountKey) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        let photo = avatar.map { #","avatar_url":"\#($0)""# } ?? ""
        let member = try Self.event(
            #"{"event_id":"$\#(local)-named","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000400000,"content":{"membership":"join","displayname":"\#(name)"\#(photo)}}"#,
            in: room)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: [member]), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        try await apply([delta], in: account)
    }

    /// Stores `room`'s `m.tag` room account data holding exactly `tags`, as a sync's room `account_data` delivers it.
    func tag(_ room: RoomId, _ tags: [String], in account: AccountKey) async throws {
        let members = tags.map { #""\#($0)":{}"# }.joined(separator: ",")
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"m.tag","content":{"tags":{\#(members)}}}"#.utf8)).root)
        let me = Self.me
        try await writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: me, in: &txn)
            }
        }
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
    func sync(
        _ messages: [SceneMessage], in account: AccountKey, history: SceneSyncHistory = .continuous, arrival: Arrival = .liveSync,
        feed: ChangeFeed = ChangeFeed()
    ) async throws {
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
            try ServerOrderedBatch(room: room, events: try (byRoom[room] ?? []).map { try $0.batchEvent() }, arrival: arrival, edges: .sync(edges))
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
        let keyed = room.state.enumerated().filter { !$0.element.stateKey.isEmpty }
        for (index, extra) in room.state.enumerated() where extra.stateKey.isEmpty {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-state\#(index)","type":"\#(extra.type)","state_key":"","sender":"\#(extra.sender.rawValue)","origin_server_ts":1700000000000,"content":\#(extra.content)}"#,
                    in: room.room))
        }
        for (index, user) in ([me, alice] + room.others).enumerated() where !keyed.contains(where: { $0.element.stateKey == user.rawValue }) {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room.room))
        }
        for (index, extra) in keyed {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-state\#(index)","type":"\#(extra.type)","state_key":"\#(extra.stateKey)","sender":"\#(extra.sender.rawValue)","origin_server_ts":1700000000000,"content":\#(extra.content)}"#,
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

/// One standing answer of the scene's server (`AppScene.backgroundAnswers`).
struct SceneAnswer: Sendable {
    /// The method answered.
    let method: HTTPMethod
    /// What the server answers and to which paths.
    private let reply: SceneReply

    /// Answers every `method` request to `path` with `status` and `body`.
    init(_ method: HTTPMethod, path: String, status: Int, body: String) {
        self.init(method: method, reply: .fixed(.exact(path), status: status, body: body))
    }

    /// An answer of `reply` to `method` requests.
    private init(method: HTTPMethod, reply: SceneReply) {
        self.method = method
        self.reply = reply
    }

    /// The spec's error body of a server that is temporarily unavailable.
    nonisolated static let unavailableBody = #"{"errcode":"M_UNKNOWN","error":"Temporarily unavailable"}"#

    /// `503` to every `method` request to `path`.
    static func unavailable(_ method: HTTPMethod, path: String) -> SceneAnswer {
        SceneAnswer(method: method, reply: .fixed(.exact(path), status: 503, body: unavailableBody))
    }

    /// `503` to every `method` request whose path starts with `prefix`.
    static func unavailable(_ method: HTTPMethod, prefix: String) -> SceneAnswer {
        SceneAnswer(method: method, reply: .fixed(.prefix(prefix), status: 503, body: unavailableBody))
    }

    /// The `access` requests whose path starts with `prefix` served as account data the server keeps
    /// (`HeldTransport.keepAccountData(_:pathPrefix:)`): a write is stored and taken, a read answers what the last write
    /// to its path stored.
    static func accountData(_ access: AccountDataAccess, prefix: String) -> SceneAnswer {
        SceneAnswer(method: access.method, reply: .accountData(access, prefix: prefix))
    }

    /// Whether the answer answers requests to `path`: its own path, or a prefix of it.
    func covers(_ path: String) -> Bool {
        switch reply {
        case .fixed(.exact(let own), _, _): own == path
        case .fixed(.prefix(let prefix), _, _), .accountData(_, let prefix): path.hasPrefix(prefix)
        }
    }

    /// Scripts the answer on `wire`.
    func script(on wire: HeldTransport) {
        switch reply {
        case .fixed(.exact(let path), let status, let body): wire.answer(method, path, status: status, body: body)
        case .fixed(.prefix(let prefix), let status, let body): wire.answer(method, pathPrefix: prefix, status: status, body: body)
        case .accountData(let access, let prefix): wire.keepAccountData(access, pathPrefix: prefix)
        }
    }
}

/// What a scene answer answers and to which paths.
private enum SceneReply: Sendable {
    /// The same status and JSON body to every request of the path or prefix.
    case fixed(SceneAnswerPath, status: Int, body: String)
    /// The account data the server keeps under the prefix, read or written.
    case accountData(AccountDataAccess, prefix: String)
}

/// Which paths a scene answer answers.
enum SceneAnswerPath: Sendable {
    /// One path.
    case exact(String)
    /// Every path that starts with this prefix.
    case prefix(String)
}

/// The scene's settle, handed to the doubles whose waits a test awaits (the held wire's waits for requests, the
/// milestones' wait), so those waits fail at rest like any settle of the scene instead of waiting for the watchdog.
@MainActor
final class SceneWaiter {
    /// The scene; none for a double a test builds on its own, whose waits then fail at once.
    weak var scene: AppScene?

    /// No scene yet.
    nonisolated init() {}

    /// Settles the scene until `done` holds.
    func settle(until done: () -> Bool, sourceLocation: SourceLocation) async {
        guard let scene else {
            Issue.record("no scene runs this wait", sourceLocation: sourceLocation)
            return
        }
        await scene.settle(until: done, sourceLocation: sourceLocation)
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
/// Every intent row of an account, as a failure message names them: kind, state, step, attempts and last failure.
enum IntentRowsReport: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row as text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT kind || ' state ' || state || ' step ' || step || ' attempts ' || attempts || ' last ' || ifnull(last_failure, '-') || ' end ' || ifnull(terminal_reason, '-') FROM intent ORDER BY created_commit"
    }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

extension AppScene {
    /// Every intent of `account` as one line each, for a failure message: which work is stuck, at which step, and why.
    func intentReport(of account: AccountKey) async -> String {
        guard let pool = try? readers(of: account) else {
            return "no readers"
        }
        let rows = (try? await pool.read { snapshot throws(StoreFailure) in try snapshot.query(IntentRowsReport.all, NoBindings()) }.value) ?? []
        return rows.isEmpty ? "no intents" : rows.joined(separator: "; ")
    }
}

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

/// One further state event of a scene room, with an empty state key unless a test names one (a member's own event).
struct SceneState: Sendable {
    /// Its event type.
    let type: String
    /// Its content as JSON text.
    let content: String
    /// Its sender: Alice unless a test names another (an upgrade's tombstone or create event from another server).
    var sender: UserId = AppScene.alice
    /// Its state key: empty, or a member's user ID for a member event that replaces the scene's plain join.
    var stateKey: String = ""

    /// A room's `m.room.encryption` (Megolm), set at join.
    static let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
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
    /// Its `unsigned` object as JSON text, as the server adds it (a leave's `prev_content`).
    var unsigned: String? = nil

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
        let extra = unsigned.map { #","unsigned":\#($0)"# } ?? ""
        let json = #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)\#(key)\#(extra)}"#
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
    /// The launched window shows no account session: the launch failed (its settle recorded why), and a test that went
    /// on would read a session that does not exist.
    case noSession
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

/// The folders a scene's process listed through its temporary root's seam, in order: a test reads whether anything
/// listed the temporary folder itself on a path a person waits on.
final class TemporaryListings: Sendable {
    /// The folders listed.
    private let state = Mutex<[URL]>([])

    /// Nothing listed.
    init() {}

    /// Records a listing of `folder`.
    func record(_ folder: URL) {
        state.withLock { $0.append(folder.standardizedFileURL) }
    }

    /// Every folder listed so far, in order.
    var folders: [URL] {
        state.withLock { $0 }
    }

    /// How many listings named `folder`.
    func count(of folder: URL) -> Int {
        let wanted = folder.standardizedFileURL
        return state.withLock { $0.filter { $0 == wanted }.count }
    }
}
