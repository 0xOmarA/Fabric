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
/// `ManualTimeSource`) and nothing else. Everything the window, the runtime, the stores and the request code do is the
/// shipping code: the transport is the production URL loading system (`systemTransport`), and its requests reach
/// tuwunel through the capability server's listener, the homeserver the user signs in to.
///
/// The test drives the app headlessly through its presentation layer, as a user would: the sign-in form's model, the
/// window's session, the composer. It never builds a component the composition builds (lint L42); a backend that is
/// built but not wired is a capability that fails.
///
/// Time: the composition runs on `time`, which only the server's `Timeline` moves, together with the listener's virtual
/// clock. `settle(_:until:)` settles both and reads the condition; at rest short of it, the composition's own short
/// timers run (deadlines within `restPatience` of what the wait already passed: the commit signal's trailing edge, a
/// short poll), and a rest with no such deadline fails at once with the clock's report. A backoff or a timeout is the
/// test's to advance. Nothing waits on real time.
///
/// ```swift
/// let app = try await CapabilityApp.launch(on: server)
/// let session = try await app.signIn(alice)
/// try await app.open(room)
/// try await app.send("hello", in: room)
/// await app.quit()
/// ```
@MainActor
final class CapabilityApp {
    /// The server the app signs in to.
    let server: CapabilityServer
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
    /// The operating-system parts.
    let system: AppSystem
    /// The Mac the app runs on: its notification center, Keychain, data root and signals.
    let mac: CapabilityMac
    /// The AppKit parts.
    let parts: InterfaceParts
    /// The shipping composition root.
    let composition: AppComposition
    /// The composition as a host of the server's timeline.
    let host: ComposedAppHost
    /// The app role's run.
    private let run: Task<AppRunEnd, Never>

    /// The most clock time one wait lets pass at rest: the composition's trailing-edge windows and short polls, never a
    /// backoff or a deadline a test is about (AppScene's rest patience).
    static let restPatience = Duration.seconds(1)
    /// The most deadlines one wait passes at rest before it fails: a timer that keeps re-arming at once never lets the
    /// clock reach the patience.
    static let restDeadlines = 1_000
    /// The most deadlines the quit passes before it fails: the teardown's own bounds are a handful.
    static let teardownDeadlines = 1_000

    /// Composes the app over `mac` (a Mac of its own, whose app registers no agent, by default), launches it as
    /// `applicationWillFinishLaunching` does and joins it to `server`'s timeline through its listener; its calls use
    /// `calls`' media (an engine that refuses every session unless the test gives one that answers).
    static func launch(
        on server: CapabilityServer, mac: CapabilityMac? = nil, calls: any CallMediaMaking = RefusingCallMedia()
    ) async throws -> CapabilityApp {
        let app = try CapabilityApp(server: server, mac: try mac ?? CapabilityMac(), calls: calls)
        _ = await server.timeline.join(app.host, through: server.listener)
        return app
    }

    /// The composition's parts over `mac`, its run started as a tracked task of the Mac's clock.
    private init(server: CapabilityServer, mac: CapabilityMac, calls: any CallMediaMaking) throws {
        self.server = server
        self.mac = mac
        let time = mac.time
        self.time = time
        let root = mac.root
        let paths = mac.paths
        let build = mac.build
        let census = ResourceCensus(activity: time.activity)
        let system = AppSystem(
            paths: paths, namespace: mac.namespace, keychain: mac.keychain,
            transport: systemTransport(appVersion: "capability", census: census),
            presenter: RecordingPresenter(center: mac.notifications, build: build, label: "app"), platformSignals: mac.signals.app,
            systemEvents: NoSystemEvents(), inputIdle: RecentInput(), host: FixedHost(), build: build, probe: mac.probe,
            registration: mac.registration, migrations: .current, time: time.timeSource, syncJitter: .none,
            location: FixedLocationSource(.refused(.restricted)), census: census)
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
            locale: Locale(identifier: "en_US_POSIX"), webSessions: RecordedBrowser(), prompts: prompts, preferences: MemoryWindowPreferences(),
            calls: calls, systemSettings: RecordedSettingsPanes(), timeZone: SystemTimeZone(center: NotificationCenter(), current: { .gmt }),
            appActivity: ActiveApplication(), poster: announcements, agentHelperPath: Self.agentHelperPath, sounds: SilentAlertSounds(),
            capture: .silent())
        self.parts = parts
        let composition = AppComposition(parts: parts, interval: Signposts.begin(.launchFirstFrame), signIn: .none)
        self.composition = composition
        host = ComposedAppHost(
            name: "app", root: root, time: time, exchanges: census.counter(CensusName("net.inFlight")), frames: frames, beside: mac.agentExchanges)
        composition.prepareWindow()
        let operation: @MainActor () async -> AppRunEnd = { await composition.run(system) }
        run = time.activity.root("capability.run", operation: operation)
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
    /// then the user and password. Returns the shown session once the runtime owns the account.
    func signIn(_ account: TestAccount) async throws -> AccountSession {
        let composition = composition
        let milestones = milestones
        try await settle("the sign-in form") { milestones.contains("firstFrame") && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw CapabilityFailure.noSignInForm
        }
        let homeserver = server.homeserver.absoluteString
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
        return session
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

    /// Types `text` into the shown room's composer and presses Return.
    func send(_ text: String) async throws {
        guard let composer = try window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        await act {
            composer.textView.setDocument(RichDocument(blocks: [.paragraph([.text(UserText(text))])]))
            composer.send()
        }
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

    /// `settle(_:until:)` for a condition that reads actor state (an ownership state, a store row).
    func settle(_ what: String, untilAsync done: () async -> Bool) async throws {
        var passed = Duration.zero
        for _ in 0...Self.restDeadlines {
            try await server.timeline.settle()
            if await done() {
                return
            }
            guard let next = time.nextDeadline, passed + next.after <= Self.restPatience else {
                throw CapabilityFailure.rested(what, report: "\(time.report)")
            }
            let step = Duration.milliseconds(max(ComposedAppHost.millisecondsReaching(next.after), 1))
            passed += step
            try await server.timeline.advance(by: step)
        }
        throw CapabilityFailure.rested(what, report: "more than \(Self.restDeadlines) deadlines: \(time.report)")
    }

    /// Quits the app as Fabric › Quit does and waits for its run to end, moving the composition's clock to each next
    /// deadline of its teardown (the final pass's bound) whenever it rests short of the end; the timeline no longer
    /// moves it afterwards. A second quit does nothing.
    func quit() async {
        guard !host.hasEnded else {
            return
        }
        host.end()
        let composition = composition
        let frames = frames
        let quitting: @MainActor () async -> QuitProgress = { await composition.quit() }
        let asked = time.activity.root("capability.quit", operation: quitting)
        for _ in 0...Self.teardownDeadlines {
            _ = await time.activity.quiescent(waitingOnlyOn: host.outsideWaits)
            if composition.phase == .ended || composition.phase == .failed {
                break
            }
            if frames.frameWanted {
                let frame: @MainActor () async -> Void = { frames.refresh() }
                await time.activity.root("capability.frame", operation: frame).value
                continue
            }
            guard let next = time.nextDeadline else {
                break
            }
            await time.advance(by: next.after)
        }
        _ = await asked.value
        _ = await run.value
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
    /// The Add menu's item asked the file chooser with other `visual` flags than its own (true for Photos…).
    case chooser(String, asked: [Bool])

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
        case .chooser(let item, let asked): "\(item) asked the file chooser with the visual flags \(asked)"
        }
    }
}
