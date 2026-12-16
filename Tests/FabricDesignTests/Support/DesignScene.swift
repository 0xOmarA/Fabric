import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricMedia
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The production app role over the corpus's in-process worlds (DESIGN.md 5.2, 5.4; W14.17): the app's
/// `AppComposition`, `AppProcess`, runtime, stores, launch path and window, composed as U-APP-SCENE's deterministic
/// `AppScene` composes them: one `ManualTimeSource` for `AppSystem`, the custodian, `InterfaceParts` and the worlds;
/// FabricNet's real request code over `DesignWire` to the `MemoryHomeserver` worlds of `example.org` and
/// `example.net`; the scene's wake, so `settle(_:until:)` awaits frames, observation, milestones, arrivals and answers
/// and fails at quiescence; `InterfaceParts(presentation: .offscreen, ...)`; a Keychain in memory; the quiet presenter
/// or row 19's denied one. The scene starts no process and opens no socket.
///
/// Every settle and rest holds the rest rule (BB 3.7, CR-W13-168): once the composition is at rest and the main queue
/// drained, the exchanges FabricNet has on the wire (the census's `net.inFlight`) must equal the requests the worlds hold
/// (`DesignWire.heldByWorlds`). A wait that finds them differing ends there, naming both counts, without moving the clock:
/// something is on its way between FabricNet and the worlds that no tracked task waits for.
///
/// Noor Haddad signs in through the window's sign-in form with her password (`signIn()`), so every message a render
/// shows came through Fabric's sign-in, sync, decryption and send paths. A scene is used through
/// `DesignScene.run(presenter:_:)`, which quits the app and shuts the worlds down whatever the body does, and fails the
/// scene unless it ended quiescent (`DesignSceneEnd.problems`): its app quit, no sleeper on its clock, no tracked task
/// alive and no file the app opened still open, so every design scene checks its end as `designSceneEndsQuiescent` does.
@MainActor
final class DesignScene {
    /// Fabric's account.
    nonisolated static let noor = CorpusPerson.noor

    /// The scene's one clock.
    let time: ManualTimeSource
    /// What wakes `settle`: frames asked for, milestones, requests arriving and answered, observed changes.
    let wake = WakeSignal()
    /// The worlds.
    let worlds: DesignWorlds
    /// Fabric's wire to the worlds.
    let wire: DesignWire
    /// The exchanges FabricNet has on the wire (`net.inFlight` of `system.census`).
    private let inFlight: LiveCounter
    /// The data root.
    let paths: FabricPaths
    /// The data root's folder.
    let root: URL
    /// The Keychain.
    let keychain: MemoryKeychain
    /// The Keychain namespace of the scene.
    let namespace: KeychainNamespace
    /// The launch milestones.
    let milestones: RecordedMilestones
    /// The window's frames.
    let frames: HandFrames
    /// The browser sheets the sign-in opens.
    let browser = ScriptedBrowser()
    /// The answers to the window's questions.
    let prompts = ScriptedPrompts()
    /// The call media: the scripted engine the corpus's calls run on (row 23).
    let callMedia = ScriptedCallMedia()
    /// The operating-system parts.
    let system: AppSystem
    /// The AppKit parts.
    let parts: InterfaceParts
    /// The display options Fabric's drawing follows, injected as DESIGN.md 5.3 says: each render sets them from its
    /// request (set C's Increase Contrast, set D's Reduce Transparency), so no render reads the Mac's own settings and an
    /// increased-contrast render draws Fabric's increased-contrast values, which no offscreen appearance reports (5.4).
    /// Animated pictures default to their first frame so renders have no playback deadlines.
    let displayOptions = DisplayOptionsSource.fixed(DisplayOptions(autoplay: .off))
    /// The composed app role.
    let composition: AppComposition
    /// Noor's account on `example.org` as registration left it: the corpus writes her room profile with its device,
    /// as a server copies a profile into the member event of each room she joins.
    let noorAccount: ModelAccount
    /// The app role's run, once launched.
    private var appRun: Task<AppRunEnd, Never>?
    /// The media reads a clone's template's worlds answered (`mediaReads()`); none for a scene of its own.
    private let inheritedMediaReads: [MediaRead]
    /// The sign-in surfaces the corpus added over the scene's process (row 1's further accounts), each built inside a
    /// scene operation (`addSignIn()`); the rest report names each one's state.
    private(set) var addedSignIns: [SignInSurface] = []
    /// The external waits only the test ends: requests parked on a world, and the waits of the scripted doubles.
    private let testEndedWaits: Set<String> = DesignScene.endWaits

    /// The external waits a scene's end may still find a task in: the ones only the test ends. A task left in one after
    /// the quit is a leak `designSceneEndsQuiescent` reports (a live task), never a wait that hangs the run.
    nonisolated static let endWaits: Set<String> = [
        DesignWire.parkedExchange, "app.quitDecision", "ui.uiaStage", "ui.webAuthentication", "settings.systemTimeZone",
    ]

    /// The most clock time one wait lets pass at rest: the composition's trailing-edge windows and short polls, never a
    /// backoff or a deadline a render is about (AppScene's rest patience).
    nonisolated static let restPatience = Duration.seconds(1)
    /// The most deadlines one wait passes at rest before it fails.
    nonisolated static let restDeadlines = 1_000
    /// The most times one wait moves the clock to an account's next start after its store did not open, beyond the
    /// rest patience, before it fails saying so.
    nonisolated static let accountStartRetries = 5
    /// The most frames one wait runs in a row while the composition is otherwise at rest.
    nonisolated static let restFrames = 1_000

    /// The test file system's world over every account store the app opens, for a scene composed with faultable
    /// storage (row 19's full disk): faults are armed on it, never on a disk image.
    let storage: SQLiteTestWorld?

    /// The scene's parts, composed but not launched, on a fresh clock whose worlds start at the corpus's first instant
    /// (`MemoryHomeserver.defaultEpoch`, Monday 2026-10-26 09:00 UTC), posting through `presenter`, with the account
    /// stores on the test file system when `storage` asks for it. The process reaches the wire through what `handOff`
    /// makes of it: the wire itself, unless a test of the rest rule puts a gate of its own in between, which stands for a
    /// hand-off FabricNet's activity does not track.
    ///
    /// With `template`, the scene is a clone of it (`DesignCorpusTemplate`, DESIGN.md 5.2): its worlds are forks of the
    /// template's on `time`, which the caller already moved to where the template's clock stopped; its data root is a
    /// copy of the template's, or of `clonedRoot` (an image of it), copy-on-write clones on APFS, its media caches
    /// included, so the window draws the photos the template's window read; its Keychain holds the template's items under
    /// the template's namespace; and Noor is the template's account, registered there. The scene's theme store is
    /// isolated unless a test explicitly exercises live drawing through the process-wide theme.
    init(
        presenter: DesignScenePresenter, storage kind: DesignSceneStorage, handOff: DesignHandOff, time: ManualTimeSource, template: DesignTemplate?,
        root clonedRoot: URL? = nil, keptAs name: String? = nil, runningTheme: RunningTheme = RunningTheme()
    ) throws {
        RenderProcess.prepare()
        self.time = time
        worlds = template.map { DesignWorlds(forking: $0.worlds, time: time) } ?? DesignWorlds(time: time)
        inheritedMediaReads = template.map { Self.mediaReads(of: $0.worlds).filter { $0.answer == .answered(200) } } ?? []
        wire = DesignWire(worlds: worlds, wake: wake)
        milestones = RecordedMilestones(wake: wake)
        frames = HandFrames(wake: wake)
        let root: URL
        if let template {
            root = try TestScratch.newFolder(named: "design-clone").appending(path: "root", directoryHint: .isDirectory)
            do {
                try FileManager.default.copyItem(at: clonedRoot ?? template.root, to: root)
            } catch {
                throw DesignSceneFailure.world("the template's data root could not be cloned: \(error)")
            }
        } else if let name {
            /* A template's data root outlives the test that builds it: every later scene of the process clones it. */
            root = try TestScratch.processFolder().appending(path: "design-templates/\(name)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            } catch {
                throw DesignSceneFailure.world("the template's data root could not be made: \(error)")
            }
        } else {
            root = try TestScratch.newFolder(named: "design-app-root")
        }
        self.root = root
        paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        switch kind {
        case .plain: storage = nil
        case .faultable: storage = try TestStorage.world(at: paths.accounts)
        }
        keychain = template?.keychain.duplicate() ?? MemoryKeychain()
        namespace = template?.namespace ?? KeychainNamespace.testRun("w1417-\(UUID().uuidString.prefix(8))")
        let exportFile = try TestScratch.newFolder(named: "design-export").appending(path: "fabric-logs.txt")
        let notifications: any NotificationPresenter =
            switch presenter {
            case .quiet: QuietPresenter()
            case .denied: DeniedPresenter()
            case .held(let presenter): presenter
            }
        system = AppSystem(
            paths: paths, namespace: namespace, keychain: keychain, transport: handOff(wire), presenter: notifications,
            platformSignals: LocalOnlySignals(), systemEvents: NoSystemEvents(), inputIdle: RecentInput(), host: SceneHostIdentity(),
            build: BuildStamp(bytes: [1, 4, 17]), probe: NoHolderProbe(), registration: .skipped, migrations: .current, time: time.timeSource,
            syncJitter: .none)
        inFlight = system.census.counter(CensusName("net.inFlight"))
        var interface = InterfaceParts(
            frames: frames, presentation: .offscreen(SurfaceRecorder()), exporter: RecordedExports(), chooser: ChosenFile(url: exportFile),
            activator: RecordedActivations(), recording: milestones, time: time.timeSource, clock: TimeSourceInstantClock(time.timeSource),
            locale: Self.interfaceLocale, webSessions: browser, prompts: prompts, preferences: MemoryWindowPreferences(),
            calls: callMedia, systemSettings: RecordedSettingsPanes(), timeZone: SystemTimeZone(center: NotificationCenter(), current: { .gmt }),
            appActivity: ActiveApplication(), agentHelperPath: Self.agentHelperPath, echoClock: Self.echoClock(on: time),
            displayOptions: displayOptions, sounds: SilentAlertSounds(), capture: .silent(),
            links: RecordedLinkOpener(file: root.appending(path: AppLinkOpening.recordFileName, directoryHint: .notDirectory)))
        interface.runningTheme = runningTheme
        parts = interface
        composition = AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none)
        if let template {
            noorAccount = template.noorAccount
            return
        }
        guard let registered = try? worlds.org.routes.register(Self.noor.localpart, password: Self.noor.password, displayName: Self.noor.displayName)
        else {
            throw DesignSceneFailure.world("register \(Self.noor.userID)")
        }
        noorAccount = registered
    }

    /// The scene's wall clock, which echo stamps, day dividers and the replies bar's age are read from (DESIGN C40, C45,
    /// C53): the worlds' wall clock (`MemoryHomeserver.now`, the corpus's first instant when the clock starts) moved by
    /// the scene's clock, never the Mac's own date, so "Today" and "Yesterday" name the corpus's days.
    static func echoClock(on time: ManualTimeSource) -> any EchoClock {
        InstantEchoClock(clock: TimeSourceInstantClock(time.timeSource), wall: MemoryHomeserver.defaultEpoch.advanced(by: time.continuous.now.offset))
    }

    /// The locale the app formats its texts in (`InterfaceParts.locale`, `Locale.autoupdatingCurrent` in the shipped
    /// app): `en_US_POSIX`, so no render depends on the Mac's region, except in set G's locale child, which sets the
    /// locale it renders before its first scene (`LocaleChild`, DESIGN.md 5.3, 5.4 step 4).
    static var interfaceLocale = Locale(identifier: "en_US_POSIX")

    /// The installed app's helper, which Settings › Agents names in renders (agent access 3.9), never the test bundle's.
    static let agentHelperPath = "/Applications/Fabric.app/Contents/Helpers/fabric-mcp"

    /// Composes a scene with `presenter`, runs `body`, then quits the app and shuts the worlds down whatever `body` did;
    /// the body's value and how the scene ended. The body's error is thrown first; a scene whose body returned and that
    /// did not end quiescent (`DesignSceneEnd.problems`: the app not quit, a sleeper left on the clock, a tracked task
    /// alive, a file the app opened still open) throws `DesignSceneFailure.notQuiescentAtEnd`, so every design scene
    /// checks its end as `designSceneEndsQuiescent` does.
    static func run<Value>(
        presenter: DesignScenePresenter = .quiet, storage: DesignSceneStorage = .plain, handOff: @escaping DesignHandOff = { $0 },
        _ body: (DesignScene) async throws -> Value
    ) async throws -> DesignRun<Value> {
        try await run(composing: { try DesignScene(presenter: presenter, storage: storage, handOff: handOff, time: ManualTimeSource(), template: nil) }, body)
    }

    /// Composes the scene `compose` makes, runs `body`, quits its app, shuts its worlds down and checks its end, as
    /// `run(presenter:storage:handOff:_:)` says.
    static func run<Value>(composing compose: () throws -> DesignScene, _ body: (DesignScene) async throws -> Value) async throws -> DesignRun<Value> {
        let outcome: Result<Value, any Error>
        let ending: DesignSceneEnding
        do {
            /* The scene's scope ends with this block, so nothing of this function keeps its app alive past it. */
            var scene: DesignScene? = try compose()
            do {
                outcome = .success(try await body(scene!))
            } catch {
                outcome = .failure(error)
            }
            ending = await scene!.finish()
            /* AppKit autoreleases the windows and controllers the scene's app made (a Settings window, a form's
               sheet); released inside a pool of its own, the scene takes them, and the models whose tasks they own,
               with it now rather than when the main queue's current block ends. */
            autoreleasepool { scene = nil }
        }
        await ending.settle()
        let value = try outcome.get()
        let end = ending.end()
        guard end.problems.isEmpty else {
            throw DesignSceneFailure.notQuiescentAtEnd(end.problems, report: end.report)
        }
        return DesignRun(value: value, end: end)
    }

    /// A Keychain holding the items this scene's Keychain holds now, for a template to give its clones.
    func keychainCopy() -> MemoryKeychain {
        keychain.duplicate()
    }

    /// Launches the app role as `applicationWillFinishLaunching` does, its run a tracked task of the scene's clock.
    func launch() {
        composition.prepareWindow()
        let composition = composition
        let system = system
        let run: @MainActor () async -> AppRunEnd = { await composition.run(system) }
        appRun = time.activity.root("scene.run", operation: run)
    }

    /// Launches the app role and signs Noor in through the window's sign-in form with her password, then settles until
    /// the window shows her account and `example.org` holds her device's keys, so peers encrypt for it. `atItsForm` is
    /// called with the form showing the server's methods, just before the password is submitted.
    func signIn(keepingFirstRun: Bool = false, atItsForm: (SignInSurface) async throws -> Void = { _ in }) async throws -> AccountSession {
        launch()
        let composition = composition
        try await settle("the sign-in form") { [milestones] in milestones.index(of: "firstFrame") != nil && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw DesignSceneFailure.noSignInForm
        }
        form.model.submitServer(worlds.org.baseURL)
        try await settle("the server's sign-in methods") {
            if case .choosing = form.model.state { true } else { false }
        }
        try await atItsForm(form)
        form.model.signIn(user: Self.noor.userID, password: Self.noor.password)
        try await settle("the signed-in account") { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        let user = try UserId(Self.noor.userID)
        let model = worlds.org.model
        try await settle("Noor's device keys on example.org") { model.devices(of: user).contains { $0.hasKeys } }
        if !keepingFirstRun {
            await finishFirstRunForSignedInScene()
        }
        return session
    }

    /// Launches the app role and continues as a guest on `example.org` through the window's sign-in form ("Continue as
    /// Guest", ES 1.4.7) with the name `name`, then settles until the window shows the guest account (row 24). The
    /// guest uploads no keys a peer waits for: row 24's room is not encrypted.
    func signInAsGuest(named name: String) async throws -> AccountSession {
        launch()
        let composition = composition
        try await settle("the sign-in form") { [milestones] in milestones.index(of: "firstFrame") != nil && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw DesignSceneFailure.noSignInForm
        }
        form.model.submitServer(worlds.org.baseURL)
        try await settle("the server's sign-in methods") {
            if case .choosing = form.model.state { true } else { false }
        }
        form.model.continueAsGuest(name: name)
        try await settle("the signed-in guest") { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        await finishFirstRunForSignedInScene()
        return session
    }

    /// Signed-in fixtures dismiss onboarding explicitly before rendering the account's other surfaces.
    func finishFirstRunForSignedInScene() async {
        await operate("scene.finishFirstRun") { [composition] in
            composition.window?.firstRun?.finished()
        }
    }

    /// The users of the accounts the registry holds that the runtime owns.
    func ownedAccounts() async -> [UserId] {
        guard let process = composition.process, let rows = try? await process.registry.accounts() else {
            return []
        }
        var owned: [UserId] = []
        for row in rows {
            if case .owning = await process.runtime.coordinator.state(of: row.key) {
                owned.append(row.userId)
            }
        }
        return owned
    }

    /// Whether every account the registry holds signed in as a guest (`AccessProfile`'s guest access, EI 1.36).
    func everyAccountIsAGuest() async -> Bool {
        guard let process = composition.process, let rows = try? await process.registry.accounts(), !rows.isEmpty else {
            return false
        }
        return rows.allSatisfy { $0.access == .guest }
    }

    /// The engine the scene's calls run on.
    var callEngine: ScriptedCallEngine {
        callMedia.engine
    }

    /// The main window.
    var window: NSWindow? {
        composition.window?.window
    }

    /// The shown account's session.
    func shownSession() -> AccountSession? {
        composition.window?.session
    }

    /// Settles until `done` holds: waits for the next event (a frame asked for, a milestone, a request arriving or
    /// answered, a change of a model `done` read) after each look, running one of the window's frames whenever its
    /// scheduler wants one. At rest the composition's own short timers run (the clock moves to its next deadline while
    /// that lies within `restPatience` of what this wait already passed). At rest with `done` false and no deadline that
    /// near, nothing more happens without the test, so the wait fails there with the clock's report: a render never
    /// waits on real time and never passes on a state that cannot come.
    func settle(_ what: String, until done: () -> Bool) async throws {
        try await settle(what, observing: { observing(done) }, plain: { done() })
    }

    /// `settle(_:until:)` for a condition that reads actor state (a store snapshot, a world's model, a peer): the same
    /// events wake it, except observed changes, and it rests and fails the same way.
    func settle(_ what: String, untilAsync done: () async -> Bool) async throws {
        try await settle(what, observing: done, plain: done)
    }

    /// The loop of both waits: `observing` reads the condition while recording what wakes it, `plain` reads it again at
    /// rest; each rest short of the condition passes the next deadline within the patience or ends the wait failed.
    private func settle(_ what: String, observing: () async -> Bool, plain: () async -> Bool) async throws {
        var passed = Duration.zero
        var starts = 0
        for _ in 0...Self.restDeadlines {
            switch await waitForEvents(observing: observing, plain: plain) {
            case .held:
                return
            case .cancelled:
                throw CancellationError()
            case .framingAtRest(let frames):
                throw DesignSceneFailure.framingAtRest(what, frames: frames)
            case .exchangesUnmatched(let exchanges):
                throw DesignSceneFailure.exchangesUnmatched(what, exchanges)
            case .resting:
                break
            }
            guard let next = time.nextDeadline, passed + max(next.after, .zero) <= Self.restPatience else {
                /* An account whose store did not open (a transient I/O or busy answer, as a loaded Mac gives) starts again
                   at its ownership deadline, beyond the patience: the wait goes there instead of resting short of the
                   account's own start, and says by name when the store never opens. */
                if let start = await accountStartDue(), starts < Self.accountStartRetries {
                    starts += 1
                    await move(by: start.after, because: "settle \(what): \(start.account)'s store did not open; its start is due again")
                    continue
                }
                if let account = await accountWhoseStoreDidNotOpen() {
                    throw DesignSceneFailure.storeDidNotOpen(what, account: account, report: await restReport())
                }
                throw DesignSceneFailure.rested(what, report: await restReport())
            }
            /* A deadline the clock already reached (none should be parked) wakes without moving the clock and never
               lengthens the patience. */
            let step = max(next.after, .zero)
            passed += step
            await move(by: step, because: "settle \(what): next deadline \(next)")
        }
        throw DesignSceneFailure.rested(what, report: "more than \(Self.restDeadlines) deadlines: \(await restReport())")
    }

    /// The registered account whose runtime could not start because its store answered a transient failure (I/O or
    /// busy), with how far the clock must move to its ownership's next start; nil when no account waits so.
    private func accountStartDue() async -> (account: String, after: Duration)? {
        guard let account = await accountWhoseStoreDidNotOpen(),
            let sleeper = time.sleepers.first(where: { $0.label == "ownership.account.deadline" && $0.clock == .continuous })
        else {
            return nil
        }
        return (account, max(sleeper.deadline - time.continuous.now.offset, .zero))
    }

    /// The registered account whose ownership is blocked on a runtime that could not start because its store answered a
    /// transient failure (`storageUnavailable(.unavailable)`), nil when none is: a full, newer or damaged store is a
    /// state a scene shows, never one it waits out.
    private func accountWhoseStoreDidNotOpen() async -> String? {
        guard let process = composition.process else {
            return nil
        }
        for row in (try? await process.registry.accounts()) ?? [] {
            guard case .observing(.blocked(.composition)) = await process.runtime.coordinator.state(of: row.key),
                await process.environment.board.accountProblem(of: row.key) == .storageUnavailable(.unavailable)
            else {
                continue
            }
            return row.userId.rawValue
        }
        return nil
    }

    /// The freshness a render waits for the shown list to read (`waitForRenderable()`): live, unless a render-time state
    /// that holds sets what its list reads instead.
    var renderedFreshness = RenderedFreshness.live

    /// Every move of the scene's clock, oldest first: where the continuous clock stood, how far it moved and why, so a
    /// corpus that finds the clock past its next instant names the move that took it there.
    private(set) var moves: [ClockMove] = []

    /// Moves the clock awake by `duration` for `reason`, recording the move.
    private func move(by duration: Duration, because reason: String) async {
        moves.append(ClockMove(from: time.continuous.now.offset, by: duration, reason: reason))
        await time.advance(by: duration)
    }

    /// What the scene waits for at rest: the clock's report; the requests each world holds parked beside the exchanges
    /// tracked tasks wait on, which differ when an untracked task sent a request; each registered account's registry
    /// stage, ownership state, problem and stream standing on the freshness board, so a rest short of an account's
    /// runtime names where its creation, ownership or sync stopped; the shown list's freshness, which a render waits to
    /// be live; each sign-in surface's state and running tasks, so a rest short of a sign-in names the step it was at;
    /// and the form the window presents.
    func restReport() async -> String {
        let parked = worlds.all.flatMap { world in world.server.parked.map { "\(world.name) \($0.request.method) \($0.request.path)" } }
        let exchangeWaits = time.activity.snapshot?.external.filter { $0 == DesignWire.parkedExchange }.count ?? 0
        var accounts: [String] = []
        if let process = composition.process {
            let rows = (try? await process.registry.accounts()) ?? []
            for row in rows {
                let ownership = await process.runtime.coordinator.state(of: row.key)
                let problem = await process.environment.board.accountProblem(of: row.key)
                let standing = process.freshness.standing(of: row.key)
                accounts.append("\(row.userId.rawValue) stage \(row.stage), \(ownership), problem \(String(describing: problem)), standing \(standing)")
            }
        }
        let list = shownSession().map { "\($0.listModel.freshness)" } ?? "none"
        let windowSignIn = composition.signIn.map { ["window: \(SceneReport.state(of: $0.model))"] } ?? []
        let added = addedSignIns.enumerated().map { index, surface in "added \(index + 1): \(SceneReport.state(of: surface.model))" }
        return """
            \(time.report)
               parked requests: \(parked), exchanges tracked tasks wait on: \(exchangeWaits), \(exchanges)
               accounts: \(accounts)
               shown list: \(list)
               sign-in surfaces: \(windowSignIn + added)
               form: \(SceneReport.form(composition.window?.form?.kind, directory: composition.window?.directoryPage?.model))
            """
    }

    /// Settles until `done` holds, moving the clock to each next deadline whenever the composition rests short of it,
    /// for at most `limit` of clock: a state that comes from a deadline beyond the rest patience (a request's retries,
    /// a form's time limit) is reached on the clock, never on real time. Fails at rest with the clock's report once
    /// `limit` passed or no deadline is left.
    func settleOnClock(_ what: String, within limit: Duration, until done: () -> Bool) async throws {
        try await settleOnClock(what, within: limit) { try await self.settle(what, until: done) }
    }

    /// `settleOnClock(_:within:until:)` for a condition that reads actor state.
    func settleOnClock(_ what: String, within limit: Duration, untilAsync done: () async -> Bool) async throws {
        try await settleOnClock(what, within: limit) { try await self.settle(what, untilAsync: done) }
    }

    /// The loop of both: `attempt` settles once; each rest short of the condition moves the clock to the next deadline
    /// while `limit` allows.
    private func settleOnClock(_ what: String, within limit: Duration, attempt: () async throws -> Void) async throws {
        var passed = Duration.zero
        while true {
            do {
                try await attempt()
                return
            } catch DesignSceneFailure.rested(_, let report) {
                guard let next = time.nextDeadline, passed + max(next.after, .zero) <= limit else {
                    throw DesignSceneFailure.rested(what, report: report)
                }
                let step = max(next.after, .zero)
                passed += step
                await move(by: step, because: "settle on the clock \(what): next deadline \(next)")
            }
        }
    }

    /// Settles until the composition is at rest with no deadline within the patience. A rest that breaks the rest rule
    /// (`restEnd()`'s `exchangesUnmatched`) records an issue naming both counts; it fails no other way.
    func rest() async {
        if case .exchangesUnmatched(let exchanges) = await restEnd() {
            Issue.record("the scene came to rest with \(exchanges): \(await restReport())")
        }
    }

    /// Settles until the composition is at rest with no deadline within the patience, and says how the rest ended: at
    /// rest, or with FabricNet's exchanges on the wire and the requests the worlds hold differing, where the wait ended
    /// without moving the clock (the rest rule, CR-W13-168).
    func restEnd() async -> DesignRestEnd {
        do {
            try await settle("rest") { false }
            return .rested
        } catch DesignSceneFailure.exchangesUnmatched(_, let exchanges) {
            return .exchangesUnmatched(exchanges)
        } catch {
            return .rested
        }
    }

    /// The process's exchanges now: what FabricNet has on the wire and how many requests the worlds hold.
    var exchanges: DesignExchanges {
        DesignExchanges(onTheWire: inFlight.current, heldByWorlds: wire.heldByWorlds)
    }

    /// Moves the scene's clock by `duration` (the corpus's time between two events), then lets the composition come to
    /// rest: every timer that came due ran, and nothing was answered empty, since the worlds' long polls wait for a
    /// stimulus.
    func advance(by duration: Duration) async {
        await move(by: duration, because: "advance")
        await rest()
    }

    /// Lets the composition come to rest, then moves the clock by `duration` and lets it rest again. For a hold that
    /// starts when someone else reads a fact the test has just put on the board or settled on there: the health banner
    /// reads the board's change in a task of its own, and a clock moved before that read has landed leaves the banner's
    /// hold unexpired with nobody to move the clock again.
    func advanceFromRest(by duration: Duration) async {
        await rest()
        await advance(by: duration)
    }

    /// Spends `duration` with the Mac asleep (only the continuous clock moves), then lets the composition come to rest.
    func sleepMachine(for duration: Duration) async {
        moves.append(ClockMove(from: time.continuous.now.offset, by: duration, reason: "machine asleep"))
        await time.sleepMachine(for: duration)
        await rest()
    }

    /// The loop of `settle`: one look of `done` per event, a frame when the scheduler wants one, and the rest check.
    private func waitForEvents(observing: () async -> Bool, plain: () async -> Bool) async -> DesignWaitEnd {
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
                    guard framesAtRest <= Self.restFrames else {
                        return .framingAtRest(frames: Self.restFrames)
                    }
                    continue
                }
                if await plain() {
                    return .held
                }
                if wake.generation != generation {
                    continue
                }
                guard await mainActorWorkEnded(since: generation) else {
                    continue
                }
                if await plain() {
                    return .held
                }
                let exchanges = self.exchanges
                guard exchanges.matched else {
                    return .exchangesUnmatched(exchanges)
                }
                return .resting
            }
        }
        return .cancelled
    }

    /// Runs one refresh of `source` as a tracked task of the scene's clock, as a display link's callback runs inside the
    /// app, so what a frame starts belongs to the composition's activity.
    private func refresh(_ source: HandFrameSource) async {
        let frame: @MainActor () async -> Void = { source.refresh() }
        await time.activity.root("scene.frame", operation: frame).value
    }

    /// Whether the work already queued on the main actor when the composition came to rest ran without moving anything
    /// (AppScene's drain): one hop to the end of the main queue, after which no tracked task is busy, the activity did
    /// not pass through another quiescence and nothing woke the scene.
    private func mainActorWorkEnded(since generation: Int) async -> Bool {
        let before = time.activity.snapshot
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
        let after = time.activity.snapshot
        return wake.generation == generation && after?.busy == 0 && after?.quiescences == before?.quiescences
    }

    /// Reads `done` while recording what it observed, so a change of any observed model property wakes `settle`.
    private func observing(_ done: () -> Bool) -> Bool {
        let wake = wake
        return withObservationTracking(done) { wake.notify() }
    }

    /// The first of the next wake after `generation` and the composition's rest.
    private func nextEvent(since generation: Int) async -> DesignSceneEvent {
        let wake = wake
        let activity = time.activity
        let quiet = testEndedWaits
        return await withTaskGroup(of: DesignSceneEvent.self) { group in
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

    /// Settles until the window shows what its models hold (DESIGN.md 5.4 step 3): the shown account's list is live,
    /// the shown room's timeline holds rows, and the composition is at rest with no frame wanted. The runtime reports
    /// each account's stream standing to the window's freshness board (CR-W13-169), so a list that never loaded, is
    /// catching up or is offline is waited for and fails the render at rest, naming the account's standing
    /// (`restReport()`). The corpus ends each move of its clock with the worlds' answer to Fabric's parked long polls
    /// (`answerParkedLongPolls()`), so a seeded scene reaches its render with its list live. A state whose list is meant
    /// to read otherwise (row 17's transport failure, offline) sets `renderedFreshness` while it holds.
    func waitForRenderable() async throws {
        if let session = shownSession() {
            let freshness = renderedFreshness
            try await settle("the shown account's list to be \(freshness)") { freshness.reads(session.listModel.freshness) }
            if session.shownRoom != nil, let timeline = composition.window?.timeline {
                try await settle("the shown room's rows") { timeline.table.numberOfRows > 0 }
            }
        }
        await rest()
    }

    /// Renders the main window as `request` says into `run`, once it shows what its models hold.
    ///
    /// The window takes the request's appearance, display options and size inside a scene operation first, so what
    /// follows them (the transcript restyles for light and dark and prepares its rows again; a new width measures them
    /// again; Increase Contrast gives the cards their edge) is done before the wait, and the renderer then sets the same
    /// appearance and size and nothing changes while it draws.
    func render(_ request: RenderRequest, into run: RenderRunFolder) async throws -> RenderOutput {
        guard let window else {
            throw DesignSceneFailure.noWindow
        }
        let appearance = NSAppearance(named: RenderAppearance.name(for: request.key.appearance, contrast: request.key.contrast))
        let size = NSSize(width: request.key.size.width, height: request.key.size.height)
        let options = Self.displayOptions(of: request)
        if window.appearance?.name != appearance?.name || window.frame.size != size || displayOptions.options != options {
            let source = displayOptions
            await operate("scene.renderAppearance") {
                window.appearance = appearance
                source.set(options)
                if window.frame.size != size {
                    window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
                }
                window.layoutIfNeeded()
            }
        }
        try await waitForRenderable()
        return try WindowRenderer.render(window, request, into: run)
    }

    /// Runs `body` as a tracked task of the scene's clock named `label`, as a menu command, a button or the window's Add
    /// Account runs inside the app. A form or surface keeps, for its tasks, the activity of the task that built it
    /// (`ModelTasks`, CR-W13-91 (8)), so what `body` builds counts its searches, joins, sign-ins and account creations in
    /// the scene's activity and the scene's rest waits for them. Built from the test's own task instead, they run
    /// untracked: the scene can come to rest while a search is on its way to a world or a new account's store is being
    /// written, and its wait fails there (the cast and federation rests of run-18's admission, CR-W14-63).
    func operate(_ label: String, _ body: sending @escaping @MainActor () -> Void) async {
        await time.activity.root(label, operation: body).value
    }

    /// Shows `room` at `anchor` in `session`'s window inside a scene operation, as the room list's click runs inside the
    /// app. `AccountSession.show` builds the room's `ComposerController`, whose tasks keep the activity of the task that
    /// built it (`ModelTasks`), so its draft restore and its draft saves count in the scene's activity and the scene's
    /// rest waits for them. Shown from the test's own task, the composer's tasks run untracked: the scene can come to
    /// rest after its clock passed the draft delay while the draft is still being written, and row 10's wait for the
    /// community draft fails there.
    func show(_ room: RoomId, at anchor: TimelineAnchor = .liveEnd, in session: AccountSession) async {
        await operate("scene.showRoom") {
            session.show(room, anchor: anchor, thread: .main)
        }
    }

    /// Answers every long poll Fabric left parked on the worlds with a quiet server's empty answer (`next_batch` =
    /// `since`), lets the composition rest, and returns how many it answered.
    ///
    /// A real server answers a long poll empty at its `timeout` (30 s); the worlds park them until a stimulus instead
    /// (`parkUntilAnswered`), so a move of the corpus's clock costs no round trip per 30 s. Fabric's own first-byte
    /// deadline (45 s, then longer for each repeat) still passes while the clock moves, so Fabric counts the server
    /// unreachable after two (ES 1.3.7) and the freshness board, which the runtime feeds (CR-W13-169), shows the list
    /// offline. The corpus ends each move of its clock here (`DesignCorpus.at(_:)`): the answer is the quiet server's last
    /// one before the instant, so Fabric reaches every instant the corpus acts or renders at having just heard from its
    /// server, as it would from tuwunel. Only a `/sync` with `since` and a `timeout` above 0 is answered: a request held
    /// by `MemoryHomeserver.hold` is not parked to the context, and the corpus moves no clock while the model holds a
    /// device's syncs (row 19's catch-up holds and releases them within one step).
    @discardableResult
    func answerParkedLongPolls() async -> Int {
        let answered = answerParkedLongPollsNow()
        await rest()
        return answered
    }

    /// Answers every long poll Fabric left parked on the worlds as `answerParkedLongPolls()` does, without resting
    /// after; how many it answered.
    @discardableResult
    func answerParkedLongPollsNow() -> Int {
        var answered = 0
        for world in worlds.all {
            world.server.update { context in
                for parked in context.parked(matching: .sync) {
                    guard let since = parked.request.queryValue("since"), let timeout = parked.request.queryValue("timeout").flatMap({ Int($0) }),
                        timeout > 0
                    else {
                        continue
                    }
                    context.answer(parked.exchange, with: .response(.ok(["next_batch": .string(since)])))
                    answered += 1
                }
            }
        }
        return answered
    }

    /// Builds a production `SignInSurface` over the scene's process inside a scene operation, with the scene's browser,
    /// the window's frames and the corpus's locale, as the window's Add Account builds one (DESIGN.md 5.2 row 1); the
    /// account it creates shows as its model's `signedIn` state. Its model's tasks count in the scene's activity, so the
    /// scene's rest waits for its sign-in and for the account's creation.
    func addSignIn() async throws -> SignInSurface {
        guard composition.process != nil, composition.window != nil else {
            throw DesignSceneFailure.noWindow
        }
        let before = addedSignIns.count
        await operate("scene.addAccount") { [self] in
            guard let process = composition.process, let window = composition.window else {
                return
            }
            let locale = Self.interfaceLocale
            addedSignIns.append(SignInSurface(process: process, sessions: browser, scheduler: window.scheduler, locale: locale, options: window.parts.displayOptions) { _ in })
        }
        guard addedSignIns.count > before, let surface = addedSignIns.last else {
            throw DesignSceneFailure.noWindow
        }
        return surface
    }

    /// Settles until `model` shows its server's sign-in methods.
    func settleMethods(of model: SignInModel, _ what: String) async throws {
        try await settle(what) {
            if case .choosing = model.state { true } else { false }
        }
    }

    /// The labels of the scene's tracked tasks that are busy now, oldest first: what an action started that the scene's
    /// rest waits for.
    func busyTasks() -> [String] {
        time.activity.snapshot?.running ?? []
    }

    /// Opens File › Join Room through the window's command, inside a scene operation so the form's searches and joins
    /// are work the scene's rest waits for; the form's window and its model.
    func presentDirectory() async throws -> PresentedDirectory {
        guard let controller = composition.window else {
            throw DesignSceneFailure.noWindow
        }
        await operate("scene.joinRoom") { controller.perform(.joinRoom) }
        guard let model = controller.directoryPage?.model, let window = controller.window else {
            throw DesignSceneFailure.noWindow
        }
        return PresentedDirectory(window: window, model: model, offer: nil)
    }

    /// Opens File › Join Room through the window's command, searches the directory form for `term` and settles until
    /// its results list `room`; the form's window, which `render(_:of:into:)` draws, its model, and what the form offers
    /// for the room. The directory is browsed, never synced (DESIGN.md 5.2): the form reads the world's directory
    /// through Fabric's production search.
    func presentDirectory(searching term: String, until room: RoomId) async throws -> PresentedDirectory {
        let presented = try await presentDirectory()
        let model = presented.model
        model.search(text: term, server: nil)
        try await settle("the directory's results listing \(room.rawValue)") {
            model.state.activity == .idle && model.state.rooms.contains { $0.id == room }
        }
        guard let listed = model.state.rooms.first(where: { $0.id == room }) else {
            throw DesignSceneFailure.noWindow
        }
        return PresentedDirectory(window: presented.window, model: model, offer: model.offer(for: listed))
    }

    /// Renders `window` (the main window, or a form it presented) as `request` says into `run`, once the composition
    /// rests: the main window as `render(_:into:)` does; another window takes the request's appearance inside a scene
    /// operation first, so what follows it is done before the wait, as for the main window.
    func render(_ request: RenderRequest, of window: NSWindow, into run: RenderRunFolder) async throws -> RenderOutput {
        if window === self.window {
            return try await render(request, into: run)
        }
        let appearance = NSAppearance(named: RenderAppearance.name(for: request.key.appearance, contrast: request.key.contrast))
        let options = Self.displayOptions(of: request)
        if window.appearance?.name != appearance?.name || displayOptions.options != options {
            let source = displayOptions
            await operate("scene.renderAppearance") {
                window.appearance = appearance
                source.set(options)
                window.layoutIfNeeded()
            }
        }
        await rest()
        return try WindowRenderer.render(window, request, into: run)
    }

    /// The display options Fabric's drawing takes for `request` (DESIGN.md 5.3): its flags, which an increased-contrast
    /// key's request always sets for Increase Contrast, with autoplay off for still renders.
    static func displayOptions(of request: RenderRequest) -> DisplayOptions {
        let flags = request.displayOptions
        return DisplayOptions(
            transparency: flags.reduceTransparency == .on ? .reduced : .standard,
            contrast: flags.increaseContrast == .on || request.key.contrast == .high ? .increased : .standard,
            motion: flags.reduceMotion == .on ? .reduced : .standard,
            differentiation: flags.differentiateWithoutColour == .on ? .withoutColour : .colour, autoplay: .off)
    }

    /// The media reads the worlds received (downloads and thumbnails on the authenticated media routes), each with the
    /// media ID its path names and how it was answered: what the window fetched to draw photos, files, stickers and
    /// previews. A clone's include the reads its template's worlds answered: its app keeps what the template's app read
    /// in its own media store, so it draws them without reading them again.
    func mediaReads() -> [MediaRead] {
        inheritedMediaReads + Self.mediaReads(of: worlds)
    }

    /// The media reads `worlds` received, each with its media ID and how it was answered.
    nonisolated static func mediaReads(of worlds: DesignWorlds) -> [MediaRead] {
        let reads = RequestPattern(.get, pathPrefix: "/_matrix/client/v1/media/")
        return worlds.all.flatMap { world in
            world.server.exchanges(matching: reads).compactMap { exchange in
                guard let id = CorpusMediaID(readPath: exchange.request.path) else {
                    return nil
                }
                if case .answered(let status, _) = exchange.disposition {
                    return MediaRead(id: id, answer: .answered(status))
                }
                return MediaRead(id: id, answer: .unanswered)
            }
        }
    }

    /// The composer's draft store over the app's `ui.sqlite`, the production `DraftStoring` the window's composers save
    /// to, once the app has its process; the corpus reads drafts through it, never the file.
    var drafts: (any DraftStoring)? {
        composition.process.map(\.drafts)
    }

    /// The window's media interest: how many interests it registered with the shown account and holds, for a failure's
    /// message.
    func mediaInterestReport() -> String {
        guard let controller = composition.window else {
            return "no window"
        }
        return "subscribed \(controller.mediaInterest.statistics.subscribed), held \(controller.mediaInterest.held)"
    }

    /// Quits the app (its quit a tracked task, the clock moved to each next deadline of the teardown), shuts the worlds
    /// down unless `keepingWorlds` (a template's, which scenes fork) and reads how the scene ended. A quit that comes to
    /// rest without ending is cancelled, never awaited, so it shows as the end's phase and live tasks instead of hanging
    /// the test.
    func finish(keepingWorlds: Bool = false) async -> DesignSceneEnding {
        var ran = false
        if let appRun {
            ran = true
            let composition = composition
            let quitting: @MainActor () async -> QuitProgress = { await composition.quit() }
            let asked = time.activity.root("scene.quit", operation: quitting)
            for _ in 0...Self.restDeadlines {
                await rest()
                if composition.phase == .ended || composition.phase == .failed {
                    break
                }
                guard let next = time.nextDeadline else {
                    break
                }
                await time.advance(by: next.after)
            }
            if composition.phase == .ended || composition.phase == .failed {
                _ = await asked.value
                _ = await appRun.value
            } else {
                /* A quit that cannot end (a decision nobody answers) is the end's finding, read from its phase and its
                   live tasks; awaiting the run would hang the test instead. */
                asked.cancel()
                appRun.cancel()
            }
        }
        if !keepingWorlds {
            worlds.shutDown()
        }
        return DesignSceneEnding(launched: ran, phase: "\(composition.phase)", time: time, census: system.census)
    }

}

/// The lines of a scene's rest report that name a form's state: short enough to read in a failure, long enough to say
/// which step a sign-in or a directory form was at.
@MainActor
enum SceneReport {
    /// A sign-in model's state without its server's options, and its running tasks.
    static func state(of model: SignInModel) -> String {
        let state: String =
            switch model.state {
            case .askingServer(let problem): "askingServer(\(String(describing: problem)))"
            case .discovering: "discovering"
            case .confirmingServer(let problem): "confirmingServer(\(problem))"
            case .choosing(_, let notice): "choosing(notice: \(String(describing: notice)))"
            case .working(_, let work): "working(\(work))"
            case .showingDeviceGrant: "showingDeviceGrant"
            case .registrationRequested: "registrationRequested"
            case .signedIn: "signedIn"
            }
        return "\(state), \(model.runningTasks) tasks running"
    }

    /// The presented form: a directory's activity, notice, results and running tasks; any other form's kind.
    static func form(_ kind: PresentedFormKind?, directory: DirectoryModel?) -> String {
        if let directory {
            return "directory \(directory.state.activity), notice \(String(describing: directory.state.notice)), \(directory.state.rooms.count) rooms, "
                + "\(directory.runningTasks) tasks running"
        }
        return kind.map { "\($0)" } ?? "none"
    }
}

/// What outlives a scene for its end to be read once the scene and its app are gone: the clock and the census.
struct DesignSceneEnding {
    /// Whether the app was launched.
    let launched: Bool
    /// The composition's phase after the quit.
    let phase: String
    /// The scene's clock.
    let time: ManualTimeSource
    /// The app's census.
    let census: ResourceCensus

    /// The most rounds `settle()` runs before the end is read as it stands.
    static let settleRounds = 1_000

    /// Waits until the scene's activity stays as it is: quiescent but for the waits only the test ends, and unchanged by
    /// a hop to the end of the main queue. The models the scene's windows owned cancel their tasks as they go, and a
    /// task cancelled at a wait is busy until it ends on the main actor, so each round awaits quiescence, lets the main
    /// queue run what was queued and compares the activity before and after; a round that changed nothing ends it.
    @MainActor
    func settle() async {
        for _ in 0..<Self.settleRounds {
            _ = await time.activity.quiescent(waitingOnlyOn: DesignScene.endWaits)
            let before = time.activity.snapshot
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    continuation.resume()
                }
            }
            let after = time.activity.snapshot
            if before == after && after?.busy == 0 {
                return
            }
        }
    }

    /// How the scene ended, read now.
    func end() -> DesignSceneEnd {
        DesignSceneEnd(
            launched: launched, phase: phase, sleepers: time.sleepers.map { "\($0.label ?? "?") on \($0.clock)" },
            busyTasks: time.activity.snapshot?.busy ?? 0, liveTasks: time.activity.snapshot?.live ?? 0,
            openFiles: Self.openFiles(in: census.snapshot()), report: "\(time.report)\ncontinuous now: \(time.continuous.now.offset)")
    }

    /// The census's open files, where any is still open: the files the app opened and never closed (uploads, downloads
    /// and spills, counted where FabricNet, FabricAPI and FabricSync open them). The stores' database connections are
    /// files inside the scene's own data root, which close when the last reference to their store goes, so they are
    /// not counted here.
    private static func openFiles(in snapshot: CensusSnapshot) -> [String] {
        [CensusName("files.open")].compactMap { name in
            let count = snapshot.counts[.live(name)] ?? 0
            return count == 0 ? nil : "\(name): \(count)"
        }
    }
}

/// How a scene ended (DESIGN.md 5.2, `designSceneEndsQuiescent`): its app quit, no sleeper left on its clock, no tracked
/// task alive, and no file or database connection of the app still open.
struct DesignSceneEnd: Sendable, Equatable {
    /// Whether the app was launched.
    let launched: Bool
    /// The composition's phase at the end.
    let phase: String
    /// The sleepers still parked on the scene's clock, as `label on clock`.
    let sleepers: [String]
    /// Tracked tasks still busy.
    let busyTasks: Int
    /// Tracked tasks still alive.
    let liveTasks: Int
    /// The open files the app's census still counts, as `name: count`.
    let openFiles: [String]
    /// The clock's report at the end, for a failure's message.
    let report: String

    /// What the end leaves short of quiescent, as `designSceneEndsQuiescent` reads it: a launched app that did not end,
    /// sleepers on the clock, tracked tasks busy or alive, files the app opened still open. Empty for a quiescent end.
    var problems: [String] {
        var problems: [String] = []
        if launched && phase != "ended" {
            problems.append("the app's phase is \(phase)")
        }
        if !sleepers.isEmpty {
            problems.append("sleepers \(sleepers)")
        }
        if busyTasks != 0 || liveTasks != 0 {
            problems.append("\(busyTasks) tracked tasks busy, \(liveTasks) alive")
        }
        if !openFiles.isEmpty {
            problems.append("open files \(openFiles)")
        }
        return problems
    }
}

/// The freshness a render waits for its list to read (`DesignScene.renderedFreshness`), by kind: catching up since any
/// commit is one.
enum RenderedFreshness: Sendable, Equatable {
    /// Live.
    case live
    /// Catching up (row 19's catch-up).
    case catchingUp
    /// Offline (row 17's transport failure).
    case offline
    /// Never loaded: the first sync's skeleton not committed whole (row 20's skeleton segments).
    case neverLoaded

    /// Whether the list's `freshness` is of this kind.
    func reads(_ freshness: StreamFreshness) -> Bool {
        switch (self, freshness) {
        case (.live, .live), (.catchingUp, .catchingUp), (.offline, .offline), (.neverLoaded, .neverLoaded): true
        default: false
        }
    }
}

/// A finished scene: the body's value and how the scene ended.
struct DesignRun<Value> {
    /// What the body returned.
    let value: Value
    /// How the scene ended.
    let end: DesignSceneEnd
}

/// The notification permission a scene's presenter reports (DESIGN.md 5.2 row 19).
enum DesignScenePresenter {
    /// Authorized and posting nothing anywhere: every scene but row 19's notification tier.
    case quiet
    /// Denied in System Settings: the health tier "notifications not authorized".
    case denied
    /// Waits for an explicit fixture answer, without asking macOS.
    case held(HeldFirstRunPermission)
}

/// Where a scene's account stores live.
enum DesignSceneStorage: Sendable {
    /// The scratch folder's own file system.
    case plain
    /// The test file system's world over the accounts folder, on which row 19 arms a full disk.
    case faultable

    /// The storage the corpus `parts` need: faultable for row 19's health states, plain otherwise.
    static func needed(by parts: [CorpusPart]) -> DesignSceneStorage {
        CorpusSelection(parts).rows.contains(.health) ? .faultable : .plain
    }
}

/// Why a scene could not reach a state.
enum DesignSceneFailure: Error, Equatable {
    /// The window showed no sign-in form although no account exists.
    case noSignInForm
    /// The sign-in ended without an account shown.
    case notSignedIn
    /// The composition has no window.
    case noWindow
    /// A world refused a step of the scene's own setup.
    case world(String)
    /// The named wait came to rest with its condition false: the clock's report.
    case rested(String, report: String)
    /// The named wait came to rest because `account`'s store answered a transient failure at every start the wait moved
    /// the clock to (`DesignScene.accountStartRetries`): the clock's report.
    case storeDidNotOpen(String, account: String, report: String)
    /// The named wait ran `frames` frames in a row at rest without its condition holding.
    case framingAtRest(String, frames: Int)
    /// The named wait found the composition at rest with FabricNet's exchanges on the wire and the requests the worlds
    /// hold differing, and ended there without moving the clock (the rest rule, CR-W13-168).
    case exchangesUnmatched(String, DesignExchanges)
    /// The scene's body returned and the scene did not end quiescent: what was left, and the clock's report.
    case notQuiescentAtEnd([String], report: String)
}

/// What the scene's process reaches the wire through: the wire itself, or a gate a test of the rest rule puts between.
typealias DesignHandOff = @Sendable (any HTTPTransport) -> any HTTPTransport

/// How `DesignScene.restEnd()` ended.
enum DesignRestEnd: Sendable, Equatable {
    /// At rest.
    case rested
    /// At rest but for the rest rule: FabricNet's exchanges on the wire and the requests the worlds hold differ.
    case exchangesUnmatched(DesignExchanges)
}

/// The process's exchanges at a moment: what FabricNet has on the wire (`net.inFlight` of the scene's census) and how
/// many requests the worlds hold unanswered (`DesignWire.heldByWorlds`). Both sides of the wire act on the thread that
/// hands a request over or answers it, so at rest they are equal.
struct DesignExchanges: Sendable, Equatable, CustomStringConvertible {
    /// The exchanges FabricNet has on the wire.
    let onTheWire: Int
    /// The requests the worlds received whose reply FabricNet's observer has not heard yet.
    let heldByWorlds: Int

    /// Whether every exchange on the wire is a request the worlds hold, and the other way round.
    var matched: Bool {
        onTheWire == heldByWorlds
    }

    /// `2 on the wire, 1 held by the worlds`, for a failure's message.
    var description: String {
        "\(onTheWire) on the wire, \(heldByWorlds) held by the worlds"
    }
}

/// Why `waitForEvents` stopped.
private enum DesignWaitEnd {
    /// The condition held.
    case held
    /// The composition came to rest with the condition false.
    case resting
    /// A frame source kept asking for frames at rest.
    case framingAtRest(frames: Int)
    /// The composition looked at rest with its exchanges on the wire and the requests the worlds hold differing.
    case exchangesUnmatched(DesignExchanges)
    /// The test was cancelled.
    case cancelled
}

/// What ended one wait for the next event.
private enum DesignSceneEvent: Sendable {
    /// Something woke the scene.
    case woken
    /// The composition came to rest.
    case resting
    /// The test was cancelled.
    case cancelled
}

/// A presenter whose permission was denied: the health tier "notifications not authorized" (row 19) renders over a
/// scene composed with it (`DesignScene.run(presenter: .denied)`).
actor DeniedPresenter: NotificationPresenter {
    /// Denied.
    func authorization() async -> PresenterAuthorization {
        .denied
    }

    /// Already answered; never shows a prompt.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .notGranted
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Refused.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}

/// One media read a world received: the media ID it names and how the world answered it.
struct MediaRead: Sendable, Equatable, CustomStringConvertible {
    /// The media ID the read's path names.
    let id: CorpusMediaID
    /// How it was answered.
    let answer: MediaReadAnswer

    /// `<id>: <status>`.
    var description: String { "\(id): \(answer)" }
}

/// How a world answered a media read.
enum MediaReadAnswer: Sendable, Equatable, CustomStringConvertible {
    /// Answered with this status.
    case answered(Int)
    /// Not answered (parked, withdrawn or failed in transport).
    case unanswered

    /// The status, or `unanswered`.
    var description: String {
        switch self {
        case .answered(let status): "\(status)"
        case .unanswered: "unanswered"
        }
    }
}

/// The reads of a render's scene checked against the media its room holds.
enum MediaReads {
    /// The media of `expected` that no read answered 200 named: empty when the window read each of them.
    static func missing(_ expected: [CorpusMedia], in manifest: CorpusManifest, reads: [MediaRead]) -> [String] {
        let answered = Set(reads.filter { $0.answer == .answered(200) }.map(\.id))
        return expected.compactMap { media in
            guard let id = manifest.media[media] else {
                return "\(media): not hosted"
            }
            return answered.contains(id) ? nil : "\(media) (\(id))"
        }
    }
}

/// The directory form a scene presented: its window, its model, and what it offers for the room it was searched for.
struct PresentedDirectory {
    /// The form's window.
    let window: NSWindow
    /// The form's model.
    let model: DirectoryModel
    /// The form's offer for the room it was searched for; none when it was opened without a search.
    let offer: DirectoryOffer?
}

/// One move of a scene's clock.
struct ClockMove: CustomStringConvertible {
    /// Where the continuous clock stood.
    let from: Duration
    /// How far it moved.
    let by: Duration
    /// Why.
    let reason: String

    /// One line.
    var description: String {
        "\(from) + \(by): \(reason)"
    }
}
