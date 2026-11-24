import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation

/// The app as it ships, composed in this process for a capability test (PLAN W15.2): `AppComposition` over
/// `AppSystem` and `InterfaceParts`, the two parts `AppRole.run()` fills from the running bundle, filled here from
/// their test column instead (a scratch data root, a Keychain in memory, offscreen windows, hand-driven frames, one
/// `ManualTimeSource`, fixed accessibility display settings) and nothing else, started through the role's own interface
/// (`AppInterface`, what `AppRole.runInterface` wires): its `AppDelegate` and the events it hands the role's task, the
/// notification response delegate over the composition's router, and the role's task itself (`AppMain`), with the
/// first activation AppKit sends at launch. Everything the window, the runtime, the stores and the request code do is
/// the shipping code: the transport is the production URL loading system (`systemTransport`), and its requests reach
/// tuwunel through the app's own listener (`CapabilityServer.openListener()`), the homeserver the user signs in to.
///
/// The test drives the app headlessly through its presentation layer, as a user would: the sign-in form's model, the
/// window's session, the composer's text view; and where AppKit or the notification center call in, through the
/// delegates they call (`activate()`, `open(urls:)`, `respond(to:)`, `quit()`). It never builds a component the
/// composition builds (lint L42); a backend that is built but not wired is a capability that fails.
///
/// Time: the composition runs on `time`, which only the server's `Timeline` moves, together with its listener's virtual
/// clock. `settle(_:until:)` settles every member of the timeline and reads the condition; at rest short of it, the
/// timeline moves to the earliest deadline of ANY member, the app, the background part and the listeners (a hand-over
/// of the account at the background part's 25 to 30 s, a long poll's end at its listener), and reads again, until the
/// condition holds or the next deadline lies beyond `restCeiling` of simulated time from the wait's start, where it fails
/// with every member's next deadline and the clock's report. Before 2026-11-18 a wait moved only the app's own clock and
/// only one second in all, so a condition another member's deadline would bring was declared at rest on a busy Mac
/// (the launch ring and both-start verification tests). A test about a backoff or a timeout still advances it itself
/// and reads `timeline.now`: a wait passes up to `restCeiling` silently. Nothing waits on real time.
///
/// ```swift
/// let app = try await CapabilityApp.launch(on: server)
/// let session = try await app.signIn(alice)
/// try await app.open(room)
/// try await app.send("hello")
/// try await app.quit()
/// ```
@MainActor
final class CapabilityApp {
    /// The server the app signs in to.
    let server: CapabilityServer
    /// The app's own listener: every request of the app (and of its Mac's agent) goes through it, and its URL is the
    /// homeserver the app signs in to.
    let listener: FaultProxy
    /// The composition's one clock.
    let time: ManualTimeSource
    /// The window's frames.
    let frames: HandFrames
    /// The launch milestones.
    let milestones: RecordedMilestones
    /// The answers to the window's questions.
    let prompts: ScriptedPrompts
    /// What the app asked VoiceOver to say.
    let announcements: RecordedAnnouncements
    /// The open panels' answers (Choose Photo…'s picture).
    let files: ScriptedFiles
    /// What the offscreen presentation shows: its sheets, windows and popovers (Ask to Join's), which a test answers.
    let surfaces: SurfaceRecorder
    /// The time since the last input in the Mac's session, which the test moves to make the person idle.
    let input: SessionInput
    /// The session's lock, unlock, sleep and wake, which the test posts; nil for an app launched with none
    /// (`SessionEventSource.none`), whose runtime's event stream ends at once.
    let events: PostedSystemEvents?
    /// The operating-system parts.
    let system: AppSystem
    /// The Mac the app runs on: its notification center, Keychain, data root and signals.
    let mac: CapabilityMac
    /// The AppKit parts.
    let parts: InterfaceParts
    /// The shipping composition root.
    let composition: AppComposition
    /// The role's interface over it: the application delegate, its events, the notification response delegate.
    let interface: AppInterface
    /// AppKit's side of termination: the role's replies to `applicationShouldTerminate`.
    let termination: RecordedTermination
    /// The composition as a host of the server's timeline.
    let host: ComposedAppHost
    /// Whether the user answers the quit sheet with Quit Anyway when quitting asks it; a test that leaves it unanswered
    /// sees the quit fail.
    var answersQuitSheet = true
    /// The app role's task (`AppMain`).
    private let run: Task<Void, Never>
    /// Whether the role's task returned.
    private let ran: RunEnd
    /// Whether `quit()` was called.
    private var quitStarted = false
    /// `app.lock`, held from the launch until the app quits, as the UI role holds it for the life of its process
    /// (`AppRole.run`, backbone 3.1): the Mac's agent reads the app as running from it, steps aside at its next boundary,
    /// and never takes the account back while the app waits for it.
    private let appLock: HeldRoleLock

    /// The most simulated time one wait lets pass at rest, from its start: past the background part's hand-over of an
    /// account (25 to 30 s) and a long poll's end at its listener (30 s), well short of a backoff a test is about.
    static let restCeiling = Duration.seconds(60)
    /// The most deadlines one wait passes at rest before it fails: a timer that keeps re-arming at once never lets the
    /// clock reach the patience.
    static let restDeadlines = 1_000
    /// The most deadlines the quit passes before it fails: the teardown's own bounds are a handful.
    static let teardownDeadlines = 1_000

    /// Composes the app over `mac` (a Mac of its own, whose app registers no agent, by default) with the accessibility
    /// display settings `display` (every one off, as a Mac ships, by default), launches it as `AppRole.runInterface` and
    /// AppKit do (`applicationWillFinishLaunching`, the role's task, the first `applicationDidBecomeActive`) and joins it
    /// to `server`'s timeline through a listener of its own; its calls use `calls`' media (an engine that refuses every
    /// session unless the test gives one that answers).
    /// Its system browser sheet is `browser`: by default one that records the sessions it is asked to open and never ends
    /// them, or a `TestSheet` the test ends as the person in the sheet would. `wire` wraps the production transport
    /// (unchanged by default): a test's identity server stand-in answers its own host there and passes every other
    /// request on. A relaunch on the same Mac passes the listener of the app that quit as `reusing`: the account it
    /// signed in to keeps that homeserver.
    static func launch(
        on server: CapabilityServer, mac: CapabilityMac? = nil, calls: any CallMediaMaking = RefusingCallMedia(), display: DisplayOptions = .standard,
        browser: any WebAuthSessionStarting = RecordedBrowser(), location: any LocationSource = FixedLocationSource(.refused(.restricted)),
        wire: @escaping (any HTTPTransport, FaultProxy) -> any HTTPTransport = { transport, _ in transport },
        reusing reused: FaultProxy? = nil, sessionEvents: SessionEventSource = .none
    ) async throws -> CapabilityApp {
        let listener: FaultProxy
        if let reused {
            listener = reused
        } else {
            listener = try await server.openListener()
        }
        let mac = try mac ?? CapabilityMac()
        let app = try CapabilityApp(
            server: server, listener: listener, mac: mac, appLock: try await takeAppLock(on: mac), calls: calls, display: display, browser: browser,
            location: location, wire: wire, sessionEvents: sessionEvents)
        try await server.join(app.host, through: listener)
        return app
    }

    /// Launches the app again on the Mac of `quit`, whose agent ran alone meanwhile (`CapabilityAgent.alone(after:)`): the
    /// agent's own host leaves the timeline and the new app joins it through `quit`'s listener, the homeserver the account
    /// was signed in to, which the new app's and the agent's requests go through, so the new app's host carries the
    /// agent's exchanges again, as the first app's did.
    static func relaunch(after quit: CapabilityApp, leaving alone: AgentAlone, calls: any CallMediaMaking) async throws -> CapabilityApp {
        alone.host.end()
        let app = try CapabilityApp(
            server: quit.server, listener: quit.listener, mac: quit.mac, appLock: try await takeAppLock(on: quit.mac), calls: calls,
            display: .standard, browser: RecordedBrowser(), location: FixedLocationSource(.refused(.restricted)), wire: { transport, _ in transport },
            sessionEvents: .none)
        try await quit.server.join(app.host, through: quit.listener)
        return app
    }

    /// Takes `mac`'s `app.lock` as the UI role does before its interface (`AppRole.run`), in one attempt: the app that
    /// held it before on this Mac has quit, so a lock still held is a mistake of the test.
    private static func takeAppLock(on mac: CapabilityMac) async throws -> HeldRoleLock {
        switch await RoleLock.acquireApp(mac.paths, retryFor: .zero, time: mac.time.timeSource) {
        case .acquired(let lock): return lock
        case .heldByAnotherInstance: throw CapabilityFailure.appLock("another app on this Mac holds it")
        case .failed(let code): throw CapabilityFailure.appLock("errno \(code)")
        }
    }

    /// The composition's parts over `mac`, launched through the role's interface while it holds `appLock`, its task a
    /// tracked task of the Mac's clock.
    private init(
        server: CapabilityServer, listener: FaultProxy, mac: CapabilityMac, appLock: HeldRoleLock, calls: any CallMediaMaking,
        display: DisplayOptions, browser: any WebAuthSessionStarting, location: any LocationSource,
        wire: (any HTTPTransport, FaultProxy) -> any HTTPTransport, sessionEvents: SessionEventSource
    ) throws {
        self.server = server
        self.mac = mac
        self.listener = listener
        self.appLock = appLock
        let time = mac.time
        self.time = time
        let root = mac.root
        let paths = mac.paths
        let build = mac.build
        let census = ResourceCensus(activity: time.activity)
        let input = SessionInput()
        self.input = input
        let events: PostedSystemEvents? =
            switch sessionEvents {
            case .none: nil
            case .posted: PostedSystemEvents()
            }
        self.events = events
        let system = AppSystem(
            paths: paths, namespace: mac.namespace, keychain: mac.keychain,
            transport: wire(systemTransport(appVersion: "capability", census: census), listener),
            presenter: RecordingPresenter(center: mac.notifications, build: build, label: "app"), platformSignals: mac.signals.app,
            systemEvents: events.map { $0 as any SystemEvents } ?? NoSystemEvents(), inputIdle: input, host: FixedHost(), build: build, probe: mac.probe,
            registration: mac.registration, migrations: .current, time: time.timeSource, syncJitter: .none,
            location: location, census: census)
        self.system = system
        let frames = HandFrames()
        self.frames = frames
        let milestones = RecordedMilestones()
        self.milestones = milestones
        let prompts = ScriptedPrompts()
        self.prompts = prompts
        let announcements = RecordedAnnouncements()
        self.announcements = announcements
        let files = ScriptedFiles()
        self.files = files
        let surfaces = SurfaceRecorder()
        self.surfaces = surfaces
        let parts = InterfaceParts(
            frames: frames, presentation: .offscreen(surfaces), exporter: NoLogExport(), chooser: files,
            activator: RecordedActivations(), recording: milestones, time: time.timeSource, clock: TimeSourceInstantClock(time.timeSource),
            locale: Locale(identifier: "en_US_POSIX"), webSessions: browser, prompts: prompts, preferences: MemoryWindowPreferences(),
            calls: calls, systemSettings: RecordedSettingsPanes(), timeZone: SystemTimeZone(center: mac.zone.center, current: { [zone = mac.zone] in zone.current }),
            appActivity: ActiveApplication(), poster: announcements, screenReader: VoiceOverRunning(), agentHelperPath: Self.agentHelperPath,
            displayOptions: .fixed(display), sounds: SilentAlertSounds(), capture: .silent(),
            links: RecordedLinkOpener(file: root.appending(path: AppLinkOpening.recordFileName, directoryHint: .notDirectory)))
        self.parts = parts
        let composition = AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none)
        self.composition = composition
        let interface = AppInterface(composition: composition)
        self.interface = interface
        let termination = RecordedTermination()
        self.termination = termination
        host = ComposedAppHost(
            name: "app", root: root, time: time, exchanges: census.counter(CensusName("net.inFlight")), frames: frames, beside: mac.agentExchanges)
        interface.delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        let ran = RunEnd()
        self.ran = ran
        let operation: @MainActor () async -> Void = {
            await interface.run(system, replying: termination)
            ran.ended = true
        }
        run = time.activity.root("capability.run", operation: operation)
        interface.delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
    }

    /// The installed app's bundle, which the agent's registration stamp names (PN 1.2.3).
    static let bundlePath = "/Applications/Fabric.app"
    /// The installed app's helper, which Settings › Agents names (agent access 3.9).
    static let agentHelperPath = "/Applications/Fabric.app/Contents/Helpers/fabric-mcp"

    // MARK: Driving

    /// Runs `body` as a tracked task of the composition's clock and returns once it returned, as an AppKit event runs
    /// inside the app: the tasks it starts belong to the composition's activity, so the next settle waits for them.
    func act(_ body: @escaping @MainActor () -> Void) async {
        await time.activity.root("capability.act", operation: body).value
    }

    /// Signs `account` in through the window's sign-in form with its password, as its user would: the server's address,
    /// then the user and password. Returns the shown session once the runtime owns the account. First run covers the
    /// window after a first sign-in on this Mac; unless `keepingFirstRun`, it is finished as Done would, and the session
    /// returns once the window shows the account's conversations.
    func signIn(_ account: TestAccount, keepingFirstRun: Bool = false) async throws -> AccountSession {
        let composition = composition
        let milestones = milestones
        try await settle("the sign-in form") { milestones.contains("firstFrame") && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw CapabilityFailure.noSignInForm
        }
        let homeserver = listener.url.absoluteString
        await act { form.model.submitServer(homeserver) }
        try await settle("the server's sign-in methods") {
            if case .choosing = form.model.state { true } else { false }
        }
        await act { form.model.signIn(user: account.userID.rawValue, password: account.password) }
        try await settle("the signed-in account's session") { composition.window?.session != nil }
        guard let session = composition.window?.session, let coordinator = composition.process?.runtime.coordinator else {
            throw CapabilityFailure.notSignedIn("\(form.model.state)")
        }
        let key = session.surface.account.key
        try await settle("the runtime owns the account", untilAsync: { await coordinator.runtime(of: key) != nil })
        if !keepingFirstRun {
            try await finishFirstRun()
        }
        return session
    }

    /// Ends the first run that covers the window after a first sign-in, as its Done would, and settles until the window
    /// shows the account's conversations.
    func finishFirstRun() async throws {
        let composition = composition
        try await settle("first run started or the sign-in cover gone") {
            composition.window?.firstRun != nil || composition.window?.signInPage == nil
        }
        await act { composition.window?.firstRun?.finished() }
        try await settle("the sign-in cover gone after first run") { composition.window?.signInPage == nil }
    }

    /// The page the window's sign-in form draws, once the window shows the sign-in (no account is signed in yet).
    func signInPage() async throws -> SetupPageView {
        let composition = composition
        let milestones = milestones
        try await settle("the sign-in form") { milestones.contains("firstFrame") && composition.signIn != nil }
        guard let flow = composition.signIn?.controller.form as? SetupFlowController else {
            throw CapabilityFailure.noSignInForm
        }
        return flow.pageView
    }

    /// The shown session; a test that asks before signing in has made a mistake.
    var session: AccountSession {
        get throws {
            guard let session = composition.window?.session else {
                throw CapabilityFailure.notSignedIn("no session is shown")
            }
            return session
        }
    }

    /// The main window; a composition that failed before its window is a mistake of the test.
    var window: MainWindowController {
        get throws {
            guard let window = composition.window else {
                throw CapabilityFailure.noWindow
            }
            return window
        }
    }

    /// Opens `room` from the room list as the keyboard does, and settles until the window shows it with its composer.
    func open(_ room: RoomId) async throws {
        let session = try session
        let window = try window
        try await settle("the room in the list") { session.listModel.content.items.contains { $0.id == room } }
        await act { session.open(room, origin: .keyboard) }
        try await settle("the room shown with its composer") {
            session.shownRoom == room && window.pane.composer != nil && !window.timeline.displayed.isEmpty
        }
    }

    /// Types `text` into the shown room's composer one key at a time and presses Return, through the composer's text
    /// view as the keyboard reaches it (`type(_:)`, then `pressReturn(in:)`): its key rules decide what Return does, and
    /// its typing notifications and draft hear every key.
    func send(_ text: String) async throws {
        guard let composer = try window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        try await type(text)
        await pressReturn(in: composer)
    }

    /// Presses Return in `composer` as the text system reports the key: `insertNewline:` through the text view's
    /// `doCommand(by:)`, which `ComposerKeyRules` decide (send, accept the open suggestion, commit marked text).
    func pressReturn(in composer: ComposerController) async {
        await act { composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    }

    /// The messages the shown room's timeline draws, in order: each placed event's sender, event and visible text.
    func shownMessages() throws -> [ShownMessage] {
        try window.timeline.displayed.compactMap { item in
            guard case .message(let message) = item.content else {
                return nil
            }
            return ShownMessage(event: message.header.event, sender: message.header.sender, text: VisibleText.of(message.document))
        }
    }

    // MARK: Settling

    /// Settles the composition with the server until `done` holds (see the type's documentation); fails at rest.
    func settle(_ what: String, until done: () -> Bool) async throws {
        try await settle(what, untilAsync: { done() })
    }

    /// `settle(_:until:)` for a condition that reads actor state (an ownership state, a store row) or another client;
    /// an error the condition throws fails the wait with it, never reads as "not yet".
    func settle(_ what: String, untilAsync done: () async throws -> Bool) async throws {
        try await Self.settle(
            what, on: server.timeline, report: { [time] in "\(time.report)" }, wakes: { [time] in time.sleepers.first?.label ?? "untracked" },
            until: done)
    }

    /// The wait of `settle(_:untilAsync:)` on `timeline` (see the type's documentation): settles, reads `done`, and at
    /// rest moves the whole timeline to the earliest deadline of any member while it lies within `restCeiling` of the
    /// wait's start; fails with every member's next deadline, `report()` and the steps it took, each named by the member
    /// whose deadline it was and that member's earliest sleeper (`wakes()`), so a failure says what kept the clock going
    /// (the relaunched app's once-a-second yield poll, 56 of 72 steps, showed the agent never handed the account over).
    static func settle(
        _ what: String, on timeline: Timeline, report: () -> String, wakes: () -> String = { "" }, until done: () async throws -> Bool
    ) async throws {
        var passed = Duration.zero
        var steps = RestSteps()
        for _ in 0...restDeadlines {
            try await timeline.settle()
            if try await done() {
                return
            }
            guard let next = await timeline.nextDue, passed + next.after <= restCeiling else {
                let dues = await timeline.dues.map(\.description).joined(separator: ", ")
                throw CapabilityFailure.rested(what, report: "\(passed) passed, next due: \(dues.isEmpty ? "nothing" : dues); \(report())\n\(steps)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            steps.record(at: passed, by: step, owner: next.owner, sleeper: wakes())
            passed += step
            try await timeline.advance(by: step)
        }
        throw CapabilityFailure.rested(what, report: "more than \(restDeadlines) deadlines: \(report())")
    }

    /// Quits the app as Fabric › Quit does: AppKit asks the application delegate (`applicationShouldTerminate`), the
    /// role's task asks the quit question when quitting would leave an account's notifications worse (answered Quit
    /// Anyway unless `answersQuitSheet` is off), quits the composition and replies; a `true` reply is where AppKit ends
    /// the process, so the role's task is cancelled then and must return at once. Whenever the app rests short of the
    /// reply, the composition's clock moves to its next deadline (the teardown's bounds), once no request of the app is on
    /// the wire unanswered (the timeline settles it with its listener first); the timeline itself no longer moves it.
    ///
    /// Fails with the clock's report, without waiting for the task, when the app refuses to quit, rests with no deadline
    /// left, passes `deadlines` deadlines, or its task does not return once cancelled; the app's listener is closed first,
    /// so no request it still holds outlives the test. A second quit does nothing.
    func quit(deadlines: Int = teardownDeadlines) async throws {
        guard !quitStarted else {
            return
        }
        quitStarted = true
        let composition = composition
        let frames = frames
        let delegate = interface.delegate
        var asked = NSApplication.TerminateReply.terminateCancel
        await act { asked = delegate.applicationShouldTerminate(NSApplication.shared) }
        if asked == .terminateLater {
            var settledWithServer = false
            for _ in 0...deadlines {
                _ = await time.activity.quiescent(waitingOnlyOn: host.outsideWaits)
                if termination.replies.last != nil {
                    break
                }
                if answersQuitSheet, let sheet = composition.window?.quitSheet, case .asking = sheet.state {
                    await act { sheet.quitAnyway() }
                    continue
                }
                if frames.frameWanted {
                    let frame: @MainActor () async -> Void = { frames.refresh() }
                    await time.activity.root("capability.frame", operation: frame).value
                    continue
                }
                guard let next = time.nextDeadline else {
                    break
                }
                // A request on the wire (a call's hang-up the quit waits for) is the server's to answer before the
                // clock moves: the timeline settles the app with its listener first, as at any rest, so a bounded wait
                // of the quit ends by the answer when the server gives one, not by the clock moving under it.
                // Once per rest: a request the listener holds parked (a long poll) is not answered by settling again.
                if host.exchanges.current > 0, !settledWithServer {
                    do {
                        try await server.timeline.settle()
                    } catch {
                        throw await abandon("its quit did not settle with a request on the wire: \(error)")
                    }
                    settledWithServer = true
                    continue
                }
                settledWithServer = false
                await time.advance(by: next.after)
            }
        }
        host.end()
        let ended = asked == .terminateNow || termination.replies.last == true
        guard ended else {
            let why = termination.replies.last == false ? "it refused to quit" : "it rested short of quitting"
            throw await abandon(why)
        }
        // AppKit ends the process here, and the kernel lets `app.lock` go with it.
        appLock.release()
        run.cancel()
        _ = await time.activity.quiescent(waitingOnlyOn: host.outsideWaits)
        guard ran.ended else {
            throw await abandon("its task did not return once AppKit ended the process")
        }
        await run.value
    }

    /// Ends a quit that failed: the app's listener closes (every request it holds is cancelled), the role's task is
    /// cancelled and left, and the failure carries the clock's report.
    private func abandon(_ why: String) async -> CapabilityFailure {
        let report = "\(time.report)"
        await server.close(listener)
        appLock.release()
        run.cancel()
        return .notQuit(why, phase: "\(composition.phase)", report: report)
    }
}

/// The steps one rest wait moved the timeline, for its failure: how many went to each member's sleeper, and the first and
/// last few in order.
struct RestSteps: CustomStringConvertible {
    /// Steps by `owner: sleeper`.
    private var counts: [String: Int] = [:]
    /// Every step as `from+by owner: sleeper`, in order.
    private var steps: [String] = []

    /// Notes a step of `by` from `at`, to the deadline of `owner`'s `sleeper`.
    mutating func record(at: Duration, by: Duration, owner: String, sleeper: String) {
        let key = "\(owner): \(sleeper)"
        counts[key, default: 0] += 1
        steps.append("\(at)+\(by) \(key)")
    }

    /// The count, the tally, the first ten and the last ten steps.
    var description: String {
        let tally = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { "\($0.key) \($0.value)" }
        let shown = steps.count > 20 ? Array(steps.prefix(10)) + ["…"] + Array(steps.suffix(10)) : steps
        return "steps: \(steps.count) (\(tally.joined(separator: ", "))): \(shown.joined(separator: " | "))"
    }
}

/// Whether the app role's task returned.
@MainActor
final class RunEnd {
    /// It did.
    var ended = false
}

/// AppKit's side of the app's termination, as the capability harness stands for it: the role's replies to
/// `applicationShouldTerminate`, in order. A `true` reply is where AppKit would end the process.
@MainActor
final class RecordedTermination: TerminationReplying {
    /// The replies, oldest first.
    private(set) var replies: [Bool] = []

    /// Nothing replied yet.
    init() {}

    /// Records the reply.
    func reply(toApplicationShouldTerminate shouldTerminate: Bool) {
        replies.append(shouldTerminate)
    }
}

/// One message row of the shown timeline, as a capability test compares it with what the server and nio hold.
struct ShownMessage: Sendable, Equatable {
    /// The placed event.
    let event: EventId
    /// Its sender.
    let sender: UserId
    /// The text the row draws.
    let text: String
}

/// Why a capability test's app could not reach the state it was driven to.
enum CapabilityFailure: Error, CustomStringConvertible {
    /// The window showed no sign-in form.
    case noSignInForm
    /// The sign-in did not end with a shown session; the form's state.
    case notSignedIn(String)
    /// The composition has no window.
    case noWindow
    /// The shown room has no composer.
    case noComposer
    /// The composition came to rest before `what` held; the clock's report.
    case rested(String, report: String)
    /// An agent-access call was refused; its text.
    case refused(String)
    /// No `FabricHost` executable for the relay; where it was looked for.
    case missingHost(String)
    /// The Settings window or its Agents pane is not there.
    case noSettings
    /// The app did not quit: why, the composition's phase and the clock's report.
    case notQuit(String, phase: String, report: String)
    /// The Add menu's item asked the file chooser with other `visual` flags than its own (true for Photos…).
    case chooser(String, asked: [Bool])
    /// The launch could not take the Mac's `app.lock`; why.
    case appLock(String)

    /// What went wrong.
    var description: String {
        switch self {
        case .noSignInForm: "the window shows no sign-in form"
        case .notSignedIn(let state): "the sign-in ended without a session: \(state)"
        case .noWindow: "the composition has no window"
        case .noComposer: "the shown room has no composer"
        case .rested(let what, let report): "the app came to rest before \(what): \(report)"
        case .refused(let text): "the agent refused the call: \(text)"
        case .missingHost(let path): "no FabricHost executable at \(path)"
        case .noSettings: "the Settings window shows no Agents pane"
        case .notQuit(let why, let phase, let report): "the app did not quit (\(phase)): \(why): \(report)"
        case .chooser(let item, let asked): "\(item) asked the file chooser with the visual flags \(asked)"
        case .appLock(let why): "the app could not take app.lock: \(why)"
        }
    }
}
