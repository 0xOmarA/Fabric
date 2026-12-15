internal import AppKit
internal import FabricAccount
internal import FabricAPI
package import FabricCore
internal import FabricMedia
internal import FabricNet
internal import FabricPlatform
internal import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricTextLayout
internal import FabricUI
internal import FabricVoIP
internal import Foundation
internal import Synchronization
internal import os

/// The app role's composition root (backbone 10.3; ES 1.9; PN 1.8.7, 1.13): the runtime in role `.app` plus the UI.
///
/// The launch path, in order:
///
/// 1. Before `finishLaunching` (the role's entry point): `.accessory`, `app.lock`, `.regular`, the notification
///    response router installed with this composition's activation queue and deferred account access.
/// 2. Check the local stores and open the process databases alongside AppKit's main menu and
///    window shell (`prepareWindow()` in `applicationWillFinishLaunching`).
/// 3. `run(_:)`: use the opened stores to read the last selection, open the shown account's reader
///    pool, and put the room list and the selected room's timeline into the window.
/// 4. The first display refresh with the room list populated ends `launch.firstFrame` (`FirstFrameGate`). No request,
///    decryption, Keychain prompt, WebRTC factory or SwiftUI view precedes it (C83, C74).
/// 5. Then: queued destinations and activation requests open (`ActivationQueue.windowReady`), and the runtime starts
///    (ownership, sync, jobs), with the account feed relays, the receipt gate, the activation signal listener and the
///    agent registrar beside it, until the app quits.
///
/// A store that cannot be opened is a visible state with its message, never an empty or memory-only UI (C81).
///
/// Before step 2 opens anything, `NewerStoreCheck` reads every file's catalog read-only: when a newer copy of Fabric
/// already changed one past this build, the window shows the older-version page with Quit and nothing is opened,
/// registered or written, so the background part stays the newer copy's.
///
/// ```swift
/// let composition = AppComposition(parts: .production(recording: recording), interval: interval, signIn: options.signIn)
/// composition.prepareWindow()                      // applicationWillFinishLaunching
/// let status = await composition.run(system)      // the role's one task
/// ```
package final class AppComposition {
    /// The AppKit parts.
    package let parts: InterfaceParts
    /// Every destination of the UI goes through it.
    package let queue = ActivationQueue()
    /// The router's account access until the runtime exists.
    package let deferred = DeferredAccounts()
    /// The notification response router, installed before `finishLaunching`.
    package let router: NotificationResponseRouter
    /// The interval of `launch.firstFrame`, begun when the process started.
    private let interval: ActiveSignpost
    /// The main window, from `applicationWillFinishLaunching` on.
    package private(set) var window: MainWindowController?
    /// Local startup work shared by the role's entry point and the composition.
    private var openingStores: Task<StoreOpening, Never>?
    /// The process parts, once opened.
    package private(set) var process: AppProcess?
    /// Where the composition stands.
    package private(set) var phase = CompositionPhase.launching
    /// Starts each opened account's feed relay and call work inside the running task group; a tracked wait (backbone
    /// 3.7), so the loop that starts them is idle between sessions.
    private let helpers: TrackedStream<AccountHelpers>
    /// Its continuation.
    private let helperStarts: TrackedStream<AccountHelpers>.Continuation
    /// The sessions opened for accounts, by key.
    private var sessions: [AccountKey: AccountSession] = [:]
    /// What stops each opened account's helpers, by key: notified once its session is dropped (`dropSession(of:)`).
    private var helperStops: [AccountKey: WakeSignal] = [:]
    /// The work of the accounts that left: their calls ending, their helpers stopping and their surfaces closing.
    private let departures: ModelTasks
    /// How long the launch waits for the display refresh that shows its content before the runtime starts without it. A
    /// window that is hidden, minimized, covered or on another Space gets no refresh, and the engine never waits on the
    /// window being visible.
    package static let firstFrameDeadline = Duration.seconds(2)
    /// The launch's first-frame gate while the launch waits at it: a quit during the launch fires it.
    private var launchGate: FirstFrameGate?
    /// The launch's deadline for its first frame, cancelled once the gate fired.
    private let launchDeadline: ModelTasks
    /// Reads of the registry that failed while deciding whether an account is signed in (for tests and diagnostics):
    /// none of them dropped a session or said an account was signed out.
    package private(set) var unreadableRegistryReads = 0
    /// Runs after an account's surface opened and before its session is kept, while the account may still leave or
    /// another open may finish first; nothing in the app. Tests retire the account here.
    package var surfaceOpened: @MainActor (AccountKey) async -> Void = { _ in }
    /// Runs once a surface that is not kept (another open of its account finished first) closed, before the sessions
    /// are read again, while the account may still leave; nothing in the app. Tests retire the account here.
    package var surfaceDiscarded: @MainActor (AccountKey) async -> Void = { _ in }
    /// Runs when the sign-in created an account, before the registry is read to show it; nothing in the app. Tests make
    /// the registry unreadable here.
    package var signInFinished: @MainActor (AccountKey) async -> Void = { _ in }
    /// Runs once the quit alert's accounts were read and its model prepared, before it is asked; nothing in the app. Tests
    /// remove an account here.
    package var quitPrepared: @MainActor () async -> Void = {}
    /// What the window shows once the registry can be read again, while it says the list of accounts cannot be read
    /// (`showAccountsUnreadable(awaiting:in:)`); nil otherwise.
    private var awaitingAccounts: AwaitedContent?
    /// The order of the registry reads whose rows the window takes, and whether the newest one failed.
    private var accountReads = RegistryReadOrder()
    /// Runs before the registry is read after a change or an activation; nothing in the app. Tests make the registry
    /// unreadable here.
    package var accountsReading: @MainActor () async -> Void = {}
    /// Runs once that read ended and before its rows are applied; nothing in the app. Tests hold an older read here.
    package var accountsRead: @MainActor () async -> Void = {}
    /// Runs once the launch's read of the registry ended and before its rows are applied; nothing in the app. Tests apply
    /// a newer read here.
    package var launchAccountsRead: @MainActor () async -> Void = {}
    /// Runs once a read of the registry that decides whether an account is signed in (to open it) ended and before its
    /// answer is taken; nothing in the app. Tests apply a newer read here.
    package var accountListed: @MainActor (AccountKey) async -> Void = { _ in }
    /// The account helpers running (`app.accountHelpers`, backbone 6.4): one per opened account from its helpers' start
    /// until its session is dropped or the app quits.
    package static let liveHelpers = CensusName("app.accountHelpers")
    /// The sign-in, while the window shows it.
    package private(set) var signIn: SignInSurface?
    /// The sign-in a suite bundle starts by itself (ES-S1).
    private let suiteSignIn: SuiteSignInChoice
    /// The call a suite bundle places by itself (ES-S5).
    private let suiteCall: SuiteCallChoice
    /// The benchmark scenario a bench bundle drives (ES-S4).
    private let scenario: PerfScenarioRun
    /// The suite's own work (its call).
    private let suiteTasks: ModelTasks
    /// Whether the first frame was drawn: sessions opened from then on start watching at once.
    private var firstFrameDrawn = false
    /// Whether the app became active while the runtime did not run yet, which the runtime hears once it starts.
    private var earlyActivation = EarlyActivation.none
    /// The agent registration as last seen, once the process is open.
    package private(set) var agentStatus: AgentStatusBoard?
    /// The banners' and the notification pane's fixes, once the process is open.
    package private(set) var bannerActions: WindowBannerActions?
    /// The Dock tile's badge and menu (DESIGN.md 3.28), once the process is composed; it reads the stores from the first
    /// frame on.
    package private(set) var dock: DockController?
    /// The account-independent parts of the Settings panes and the health banners, once the process is open.
    private var sessionParts: SessionParts?

    /// A composition over `parts`, whose first frame ends `interval`, starting `signIn` by itself when no account exists,
    /// placing `call` by itself and driving `scenario` once the runtime runs.
    package init(
        parts: InterfaceParts, interval: ActiveSignpost, signIn: SuiteSignInChoice, call: SuiteCallChoice = .none, scenario: PerfScenarioRun = .none
    ) {
        self.parts = parts
        self.interval = interval
        /* The composition's own work counts in its activity, whatever task built the composition: built from a task
           outside it (the app's launch, a test), the roots would take that task's activity and run uncounted, so a
           manual clock's rest would not wait for a departure still closing its surface, nor for the first-frame
           deadline to park its sleep. Production's activity is untracked, as before. */
        let census = ResourceCensus(activity: parts.time.activity)
        departures = ModelTasks(census: census)
        launchDeadline = ModelTasks(census: census)
        suiteTasks = ModelTasks(census: census)
        suiteSignIn = signIn
        suiteCall = call
        self.scenario = scenario
        router = NotificationResponseRouter(routing: .ui(queue), resolver: StoreDestinationResolver(readers: deferred), submitters: deferred)
        let pair = TrackedStream<AccountHelpers>.makeStream()
        helpers = pair.stream
        helperStarts = pair.continuation
    }

    /// Whether the window shell is ordered in only once AppKit has finished launching the app (`launchEnded()`): a copy
    /// started for a suite run, which must never take the front by itself (B54); the shipping app orders it in when it is
    /// built, as AppKit then shows it at the launch's end anyway.
    package var ordersWindowAtLaunchEnd = false

    var softwareUpdates: UpdateCoordinator?
    var updateSession: UpdateSession?
    var requestUpdateDrain: ((UUID) -> Void)?
    private var updateDrain: UUID?

    func prepareUpdateDrain(_ id: UUID) async -> Bool {
        guard updateSession != nil, phase == .running, canCheckpointForUpdate,
              await window?.saveDraftsForUpdate() == true, canCheckpointForUpdate else { return false }
        updateDrain = id
        return true
    }

    private var canCheckpointForUpdate: Bool {
        guard let window, window.verificationClose == nil, window.form == nil, confirmedActsBeingSaved() == 0,
              NSApp.modalWindow == nil else { return false }
        // Software Updates is itself a Preferences sheet. Its page can stay open while the update checkpoints.
        let updatePane = window.settings?.model.pane == .softwareUpdates ? window.settings?.window : nil
        guard SheetsAtQuit.innermostAttached(in: NSApp.windows, ignoring: updatePane) == nil else { return false }
        return sessions.values.allSatisfy { !$0.calls.hasActiveCall }
    }

    private var activityForUpdate: UpdateSession.AppActivity {
        let disposition: UpdateWindowIntent
        if NSApp.isHidden {
            disposition = .hidden
        } else if window?.window?.isVisible == true {
            disposition = .visible
        } else {
            disposition = .windowless
        }
        return .init(window: disposition, canCheckpoint: canCheckpointForUpdate,
                     callActive: sessions.values.contains { $0.calls.hasActiveCall })
    }

    func acknowledgeUpdateDrain() -> Bool {
        guard let updateDrain, let updateSession else { return false }
        updateSession.acknowledge(.app, transaction: updateDrain)
        return true
    }

    /// The window shell, created once (`applicationWillFinishLaunching`), after Fabric's Lato faces are registered for
    /// the process (`Typeface`, DESIGN.md principle 19), so no view measures text in a fallback face.
    @discardableResult
    package func prepareWindow() -> MainWindowController {
        if let window {
            return window
        }
        parts.applyAppearance(parts.preferences.appearance)
        Typeface.registerBundledFaces()
        let window = MainWindowController(parts: parts)
        if let pasteboard = SuiteTextInput.pasteboard {
            window.pane.pasteboard = pasteboard
        }
        window.softwareUpdates = softwareUpdates
        window.shell.rail.followUpdates(softwareUpdates) { [weak window] in window?.openSettings(.softwareUpdates) }
        window.openAccount = { [weak self] account in
            await self?.opening(for: account) ?? .unreadable
        }
        window.accountShown = { [weak self] account in
            self?.windowShows(account)
        }
        window.openLink = { [weak self] text in
            await self?.queue.open(urls: [text], origin: .window)
        }
        self.window = window
        window.present(orderingIn: !ordersWindowAtLaunchEnd)
        parts.recording.record(.windowShell)
        return window
    }

    /// AppKit has finished launching the app (`applicationDidFinishLaunching`): a suite copy's window goes on screen now.
    package func launchEnded() {
        window?.orderInAtLaunchEnd()
    }

    /// After admission and the app lock, the stores can open while AppKit creates the window.
    /// The runtime still waits for the first frame, including when these reads finish first.
    package func prepareStores(_ system: AppSystem) {
        guard phase == .launching, process == nil, openingStores == nil else { return }
        openingStores = StoreOpening.start(system)
    }

    /// Composes the process over `system`, draws the first frame from the store, then runs the runtime until the app
    /// quits; returns how the run ended.
    package func run(_ system: AppSystem) async -> AppRunEnd {
        let opening = openingStores ?? StoreOpening.start(system)
        openingStores = opening
        let window = prepareWindow()
        let result = await opening.value
        openingStores = nil
        let process: AppProcess
        switch result {
        case .opened(let ready): process = ready
        case .newer(let file, let version):
            return await stepAside(newer: file, at: version, in: window)
        case .failed(let error):
            Log.launch.fault("the app role could not be composed: \(cases: error)")
            await deferred.fail()
            window.showStatus(AppCopy.startupFailed)
            let quitting = phase == .quitting
            phase = .failed
            return quitting ? .quit : .notComposed
        }
        self.process = process
        composeProcessParts(process, in: window)
        await window.themes.open(ThemeStore(database: process.uiState.database))
        await deferred.resolve(process.runtime.accounts)
        let receipts = ReceiptGateDriver(idle: system.inputIdle, clock: parts.clock, sink: InboxReceipts(accounts: process.runtime.accounts, conversations: parts.conversations))
        window.attention.connect([process.environment.attention, receipts])
        window.publisher.observe(system.systemEvents)
        await showLaunchContent(process, in: window)
        let rooms = await firstFrame(in: window)
        parts.recording.record(.firstFrame(.now(), rooms: rooms))
        firstFrameDrawn = true
        sessions.values.forEach { $0.startWatching() }
        window.launchFrameDrawn()
        let agentLock = updateSession?.canSchedule == true ? nil : system.paths.agentLock
        let updates = softwareUpdates.map { updates in
            parts.time.activity.root("app.updates") { await updates.schedule(role: .app, agentLock: agentLock) }
        }
        defer { updates?.cancel() }
        dock?.start()
        await queue.windowReady(
            ActivationServices(
                navigator: window, requests: AgentActivationRequests(store: process.agentStore),
                resolver: StoreActivationResolver(readers: process.runtime.accounts), activator: parts.activator))
        guard case .launching = phase else {
            Log.launch.notice("the app quit during its launch; the runtime is not started")
            phase = .ended
            return .quit
        }
        phase = .running
        let updateSession = updateSession.map { updateSession in
            parts.time.activity.root("app.updateSession") {
                await updateSession.observe(.app, activity: { await self.activityForUpdate }) { transaction in
                    await MainActor.run {
                        guard self.canCheckpointForUpdate, let request = self.requestUpdateDrain else { return false }
                        request(transaction)
                        return true
                    }
                }
            }
        }
        defer { updateSession?.cancel() }
        sessions.values.forEach { $0.startFollowingOwnName() }
        parts.recording.record(.runtimeStarted(.now()))
        if case .heard = earlyActivation {
            earlyActivation = .none
            await process.runtime.activated()
        }
        placeSuiteCall(in: window)
        driveScenario(in: window, process: process)
        await runRuntime(process, receipts: receipts)
        closeMediaAtQuit()
        phase = .ended
        return .quit
    }

    /// A newer copy of Fabric already changed `file` past this build (`NewerStoreCheck`): nothing is opened, registered or
    /// written. The notification router's accounts are failed, the window shows the older-version page, whose Quit asks
    /// AppKit to quit as the Quit menu item does, and the composition is `failed`, so that quit ends the app at once.
    private func stepAside(newer file: NewerStoreFile, at version: SchemaVersion, in window: MainWindowController) async -> AppRunEnd {
        Log.launch.notice(
            "a newer copy of Fabric changed \(cases: file) to version \(version.value, privacy: .public): this copy opens, registers and writes nothing, and asks to be quit")
        await deferred.fail()
        window.showNewerVersionPage { [weak self] in
            self?.parts.activator.requestQuit()
        }
        let quitting = phase == .quitting
        phase = .failed
        return quitting ? .quit : .notComposed
    }

    /// The app quits, whichever way (the menu, the Dock, a quit event, the end of the session at log out), once every
    /// account yielded to the background part: each account's media viewer windows close, each deleting the decrypted
    /// file it shows, and every decrypted or rewritten file its media still hold is deleted (ES 1.5.6), so nothing the
    /// app decrypted stays in the temporary folder after it ends. A copy saved with Save to File… is elsewhere and stays.
    private func closeMediaAtQuit() {
        for controller in window?.quickLooks ?? [] {
            controller.window?.close()
        }
        for session in sessions.values {
            session.viewing.closeAll()
            session.surface.releaseMediaFiles()
        }
    }

    /// The app became active (`applicationDidBecomeActive`, the launch's first activation included; PN 1.8.1): while the
    /// runtime runs it reads the permission for the activation at once. AppKit activates the app before the process is
    /// opened and the first frame drawn, so an activation heard during the launch is kept and given to the runtime when it
    /// starts (after the first frame, so no permission prompt precedes it, C83); without that the launch's activation,
    /// usually the only one, would never ask for a permission that is still `notDetermined`. While the window says the
    /// list of accounts cannot be read, or the last read of the registry after a change failed (a departure it would
    /// have seen is still to be followed), the registry is read again, as at its next change. Each open account reads its
    /// own profile again, at most once per `OwnProfileReads.activationSpacing` (`AccountSession.activated()`), and a window
    /// waiting for an account's store tries it at once (`MainWindowController.storeWaitActivated()`).
    package func activated() async {
        switch phase {
        case .running:
            await process?.runtime.activated()
            sessions.values.forEach { $0.activated() }
            window?.storeWaitActivated()
            if awaitingAccounts != nil || accountReads.needsReading, let process {
                await accountsChanged(process)
            }
        case .launching:
            earlyActivation = .heard
            window?.storeWaitActivated()
        case .quitting, .ended, .failed:
            break
        }
    }

    /// The process's operating-system parts could not be described (`AppSystem.production` threw: not an assembled
    /// bundle, no data root), so `run(_:)` never starts: the window says so and the composition is `failed`, so a quit
    /// terminates at once instead of waiting for a run that does not exist. The notification router's accounts are
    /// failed by the caller (`DeferredAccounts.fail()`), which answers waiting responses `unavailable`.
    package func failBeforeComposing(_ failure: AppCompositionFailure) {
        Log.launch.fault("the app role could not be composed: \(cases: failure)")
        prepareWindow().showStatus(AppCopy.startupFailed)
        phase = .failed
    }

    /// The app is quitting (`applicationShouldTerminate`): a browser sheet of a sign-in or re-authentication closes, the
    /// shown account's typing stops and the stops are in its inbox before anything else stops (ES 1.8.6 rule 11), the
    /// cancels of verification flows whose sheet the quit closed are recorded, every call is ended and its hang-up sent or
    /// left to the next owner after at most `AccountCalls.quitHangUpBound`, every account yields and `run(_:)` returns once every lease
    /// ended. During the launch the runtime is never started and the launch's wait for its first frame ends at once, so
    /// `run(_:)` returns whether or not a display ever showed the window.
    /// Returns whether `run(_:)` is still to end (otherwise the app can terminate at once).
    package func quit() async -> QuitProgress {
        switch phase {
        case .launching:
            phase = .quitting
            launchGate?.fireWithoutFrame()
            return .stopping
        case .running:
            phase = .quitting
            // A recovery key copied in the last minute and a half goes with Fabric (`SecretCopies`).
            window?.secretCopies.clearAll()
            signIn?.authenticator.closeSession()
            sessionParts?.reauthentication.authenticator.closeSession()
            await window?.session?.composing.stopAll()
            // The presence follower of every account (its reads of the account's own presence, its waits for the sync and
            // the server's reports) ends now, its requests cancelled: nothing is to be read for a window that closes, and
            // a read in flight must not hold the quit.
            for session in sessions.values {
                session.settings.stopFollowing()
            }
            // So do the window's reads for each account (a Settings card's listing, a person's sessions, a policy
            // server's key: every read `AccountUIScope.spawn` started), which the server may never answer. An act the
            // person confirmed is recorded first, so the next owner sends it (`AccountUIScope.record(_:then:)`): its
            // record is a write into the account's own store, never a wait for the server.
            // The wait for those records is bounded (`quitRecordBound`), so Quit ends even when a record cannot be
            // made; the person was asked before quitting over a record still being made (`FabricApplication`).
            let scopes = sessions.values.map(\.ui)
            let recorded = await BoundedWait.first(
                of: {
                    for scope in scopes {
                        await scope.recordsSettled()
                    }
                    return true
                }, within: Self.quitRecordBound, on: parts.time, orElse: false)
            if !recorded {
                Log.platform.fault("a confirmed act was still being recorded at the quit's bound; it may be lost")
            }
            for scope in scopes {
                scope.cancelWorkForQuit()
            }
            // A verification sheet the quit closed cancelled its flow (`MainWindowController.clearForQuit`): the cancel is
            // recorded before the accounts yield, so the next owner sends it and the other device stops waiting.
            for session in sessions.values {
                await session.verifications.cancelsRecorded()
            }
            // Every call is ended while this process still sends for its account (a placed, answered or held call hung up,
            // an invite ringing here left to ring on the person's other devices), and the quit waits for the hang-ups at
            // most `AccountCalls.quitHangUpBound`: one still unsent then stays in the account's inbox, which the next owner
            // (the background part, once it owns the account) sends.
            _ = await AccountCalls.hangUp(sessions.values.map(\.calls), waitingAtMost: AccountCalls.quitHangUpBound)
            guard let process else {
                return .nothingToStop
            }
            await process.runtime.quit(.terminating)
            return .stopping
        case .quitting:
            return .stopping
        case .ended, .failed:
            return .nothingToStop
        }
    }

    /// Puts the shown account's content into the window: its room list and the last selected room, the sign-in when no
    /// account exists, or the unreadable state. A registry that cannot be read is said so, never taken for "no account is
    /// signed in": the window shows no sign-in and waits to show the accounts until the registry can be read.
    ///
    /// Settings can read the registry once the process is open (its Sign Out… of an account it does not list), before
    /// this read ends; when that newer read was applied first, its rows are the ones to show by, and the launch content
    /// is still shown from them unless the window already shows an account or the sign-in: applying a read after a change
    /// shows nothing of its own while no account is shown.
    private func showLaunchContent(_ process: AppProcess, in window: MainWindowController) async {
        let read = accountReads.begin()
        var accounts: [RegisteredAccount]
        do throws(RegistryFailure) {
            accounts = try await process.signedInAccounts()
        } catch {
            unreadableRegistryReads += 1
            Log.launch.error("the registry could not be read at launch: \(cases: error)")
            showAccountsUnreadable(awaiting: .launchContent, in: window)
            return
        }
        await launchAccountsRead()
        forgetDepartedAtLaunch(process)
        if !accountReads.apply(read) {
            guard window.session == nil, signIn == nil, awaitingAccounts == nil else {
                return
            }
            Log.launch.notice("a newer registry read was applied before the launch's; the launch content follows its rows")
            accounts = window.signedInAccounts
        }
        await showContent(of: accounts, process, in: window)
    }

    /// Shows the content of the signed-in `accounts`: the account of the last selection with that room, else the first
    /// account, or the sign-in when none is signed in.
    private func showContent(of accounts: [RegisteredAccount], _ process: AppProcess, in window: MainWindowController) async {
        window.signedInAccounts = accounts
        let selection: StoredSelection
        do {
            selection = try await SelectionStore(database: process.uiState.database).selection()
        } catch {
            Log.launch.error("the last selection could not be read: \(cases: error)")
            selection = .none
        }
        let selectedAccount: AccountKey? =
            switch selection {
            case .room(let account, _) where accounts.contains(where: { $0.key == account }): account
            case .room, .none: nil
            }
        guard let shown = selectedAccount ?? accounts.first?.key else {
            presentSignIn(process, in: window)
            return
        }
        let selectedRoom: RoomId? = if case .room(let account, let room) = selection, account == shown { room } else { nil }
        _ = await show(shown, of: accounts, in: window, awaiting: .launchContent, initialRoom: selectedRoom)
    }

    /// Shows the session of `account`, one of the signed-in `accounts`, in place of what the window shows, and returns
    /// it. Without one the window says why: the store page when its store cannot be read (or when it left meanwhile, which
    /// the departure's `accountsChanged` then follows), or that the accounts cannot be read, waiting to show `awaited`.
    private func show(
        _ account: AccountKey, of accounts: [RegisteredAccount], in window: MainWindowController, awaiting awaited: AwaitedContent,
        initialRoom: RoomId? = nil, keepingSignIn inline: SignInContainer? = nil
    ) async -> AccountSession? {
        switch await openingSession(for: account) {
        case .opened(let session):
            // The window refuses a session whose account left (its UI scope is dead); it shows as a departed account's.
            if window.show(session: session, initialRoom: initialRoom, keepingSignIn: inline) {
                return session
            }
            window.showStoreUnavailable(AppCopy.storeUnavailable, of: accounts.first { $0.key == account })
        case .accountsUnreadable:
            showAccountsUnreadable(awaiting: awaited, in: window)
        case .busy:
            window.showStoreBusy(of: account)
        case .unreadable, .notSignedIn:
            window.showStoreUnavailable(AppCopy.storeUnavailable, of: accounts.first { $0.key == account })
        }
        return nil
    }

    /// Says in place of an account that the list of accounts on this Mac cannot be read (never the sign-in, which would
    /// invite signing in again to an account that is signed in), and shows `awaited` once the registry can be read: at
    /// its next change or the app's next activation.
    private func showAccountsUnreadable(awaiting awaited: AwaitedContent, in window: MainWindowController) {
        awaitingAccounts = awaited
        window.showStatus(AppCopy.accountsListUnreadable)
    }

    /// The window is about to show `account`: it no longer waits for the accounts.
    private func windowShows(_ account: AccountKey) {
        awaitingAccounts = nil
    }

    /// Shows the first sign-in in the main window, or Add Account on the window that opened it.
    private func presentSignIn(
        _ process: AppProcess, in window: MainWindowController, addingAccount: Bool = false, on parent: NSWindow? = nil
    ) {
        if addingAccount, signIn != nil {
            return
        }
        let origin = addingAccount ? window.session : nil
        if case .addAccount? = window.form?.kind, origin == nil {
            window.closeForm()
        }
        awaitingAccounts = nil
        let cancel: (() -> Void)? = origin.map { _ in
            { [weak window] in
                guard let window, case .addAccount? = window.form?.kind else {
                    return
                }
                window.closeForm()
            }
        }
        let surface = SignInSurface(
            process: process, sessions: parts.webSessions, scheduler: window.scheduler, locale: parts.locale, options: parts.displayOptions, cancel: cancel
        ) { [weak self] account in
            await self?.signedIn(account)
        }
        signIn = surface
        if let origin {
            let holder = parent ?? window.window
            let available = holder?.contentView?.bounds.size ?? ShellWindow.minimumSize
            surface.fitAddAccountSheet(in: available)
            window.present(.addAccount(surface.model), in: origin.ui, controller: surface.controller, on: holder) { [weak self, weak surface] in
                guard self?.signIn === surface else {
                    return
                }
                self?.signIn = nil
            }
            guard case .addAccount(let shown)? = window.form?.kind, shown === surface.model else {
                signIn = nil
                return
            }
        } else {
            window.showForm(surface.controller)
        }
        if case .oauth(let server) = suiteSignIn {
            surface.startOAuth(on: server)
        }
    }

    /// Sign-in created `account`: the window shows it in place of the sign-in. While the registry cannot be read the
    /// window says so and shows the account once it can be read.
    private func signedIn(_ account: AccountKey) async {
        guard let window, let process else {
            return
        }
        let inline = window.signInPage as? SignInContainer
        if let flow = signIn {
            if case .addAccount(let model)? = window.form?.kind, model === flow.model {
                let fromPreferences = window.form?.parent === window.settings?.window
                window.closeForm()
                if fromPreferences { window.dismissPreferences() }
            } else if inline === flow.controller {
                flow.showCompletionProgress(for: account)
            }
        }
        signIn = nil
        await signInFinished(account)
        let read = accountReads.begin()
        let registered: [RegisteredAccount]
        do throws(RegistryFailure) {
            registered = try await process.registry.accounts()
        } catch {
            unreadableRegistryReads += 1
            Log.ui.error("the registry could not be read after a sign-in: \(cases: error)")
            showAccountsUnreadable(awaiting: .account(account), in: window)
            return
        }
        // A newer read applied meanwhile (a change the registry signalled) holds the rows to show by. Rows that apply are
        // taken as a change's are: an account they leave out (one that left while the sign-in ran, whose change read
        // started before this one and is then ignored) is dropped with its conversations' switches, and one an older
        // read left out is listed again. Showing the account lists the accounts again in Settings and names the search
        // field for them, as a change does (`MainWindowController.show(session:)`, and `showStatus(_:)` when it cannot).
        let rows = accountReads.apply(read) ? take(registered) : window.signedInAccounts
        guard let session = await show(account, of: rows, in: window, awaiting: .account(account), keepingSignIn: inline) else {
            return
        }
        let firstRun = FirstRunCoordinator(window: window, session: session, inline: window.signInPage === inline ? inline : nil)
        window.firstRun = firstRun
        firstRun.start()
        parts.recording.record(.signedIn(account, session.surface.account.deviceId))
    }

    /// The URLs of `application(_:open:)` that are not a browser session's callback: a callback goes to the sign-in's or
    /// the re-authentication's waiting session, everything else to the activation queue.
    package func takeSignInCallbacks(_ urls: [String]) -> [String] {
        let reauthentication = sessionParts?.reauthentication.authenticator
        return urls.filter { text in
            guard let url = URL(string: text) else {
                return true
            }
            if let signIn, signIn.takeCallback(url) {
                return false
            }
            return !(reauthentication?.handleOpened(url) ?? false)
        }
    }

    /// The process's parts the window's Settings, banners and re-authentication act through, built once the process is
    /// open and handed to the window (a Settings window asked for during the launch opens now).
    private func composeProcessParts(_ process: AppProcess, in window: MainWindowController) {
        let environment = process.environment
        let agent: AgentStatusBoard
        let registration: (any AgentRegistration)?
        switch process.system.registration {
        case .reconcile(let platform, _):
            agent = AgentStatusBoard(.reconciling)
            registration = platform
        case .skipped:
            agent = AgentStatusBoard(.skipped)
            registration = nil
        }
        agentStatus = agent
        let actions = WindowBannerActions(
            window: window, registration: registration, authorization: environment.authorization, bundle: BuildIdentity.bundleIdentifier)
        bannerActions = actions
        let authenticator = SystemWebAuthenticator(starter: parts.webSessions)
        let flows = SignInFlows(
            sender: environment.network.sender, authenticator: authenticator, channel: BuildIdentity.channel,
            estimate: ServerClockEstimate(time: environment.time), time: environment.time,
            devices: FileSignInDevices(file: environment.paths.signInDevices))
        let reauthentication = ReauthenticationParts(flows: flows, authenticator: authenticator, registry: process.registry)
        sessionParts = SessionParts(
            settings: SettingsContext(
                environment: environment, preferences: process.preferences, agent: agent, scheduler: window.scheduler, discovery: flows,
                timeZone: parts.timeZone, journal: process.runtime.journal),
            health: HealthInputs(
                board: environment.board, registry: process.registry, credentials: environment.credentials, signals: process.signals,
                restrictions: process.restrictions, journal: process.runtime.journal, preferences: process.preferences, agent: agent,
                systemEvents: process.system.systemEvents, time: environment.time, reminders: parts.preferences.closedReminders),
            reauthentication: reauthentication)
        window.openedSessions = { [weak self] in
            self.map { Array($0.sessions.values) } ?? []
        }
        window.unopenedMediaCaches = { [weak self] in
            let opened = Set(self?.sessions.keys.map(\.self) ?? [])
            let accounts = (try? await process.signedInAccounts()) ?? []
            return accounts.filter { !opened.contains($0.key) }.map { account in
                DiskMediaCache(
                    directory: environment.paths.account(account.key).mediaCache, census: environment.resources, listing: environment.temporary.listing)
            }
        }
        // Account Information's Sign Out of All Devices…, Deactivate Account… and a guest's Create Account… open what the
        // window presents (DESIGN 3.30.5, 3.22.11); the slots hold it weakly, and the composition keeps the window.
        let departures = AccountDepartureSlot()
        departures.register(window)
        let upgrades = GuestUpgradeSlot()
        upgrades.register(window)
        window.signedInUsers = {
            try? await process.signedInAccounts().map(\.userId)
        }
        window.processParts = WindowProcessParts(
            bannerActions: actions, damagedFiles: FileDamagedUIStateAccess(root: process.system.paths.uiStore.deletingLastPathComponent()),
            drafts: process.drafts, reauthentication: reauthentication, devicePreferences: process.preferences,
            agentApps: AgentAppsReader(
                agentStore: process.agentStore, paths: process.system.paths,
                anchor: KeychainGrantAnchor(backend: process.system.keychain, item: process.system.namespace.grantAnchorItem),
                sealing: CustodianAccessSealing(custodian: environment.custodian)),
            agentApprovals: AgentApprovals(
                agentStore: process.agentStore, paths: process.system.paths,
                anchor: KeychainGrantAnchorWriter(backend: process.system.keychain, item: process.system.namespace.grantAnchorItem),
                sealing: CustodianAccessSealing(custodian: environment.custodian), signals: process.signals, clocks: environment.serverClocks),
            agentActivity: AgentActivityReader(
                agentStore: process.agentStore, paths: process.system.paths, sealing: CustodianAccessSealing(custodian: environment.custodian),
                attachmentName: { account, event in
                    guard case .readers(let readers) = await process.runtime.accounts.readers(for: account) else {
                        return nil
                    }
                    return try? await readers.read { snapshot throws(StoreFailure) in try AttachmentNames.name(of: event, account: account, in: snapshot) }.value
                },
                conversationName: { [locale = parts.locale] account, room in
                    guard case .readers(let readers) = await process.runtime.accounts.readers(for: account) else {
                        return nil
                    }
                    return try? await readers.read { snapshot throws(StoreFailure) in try DockReads.name(of: room, locale: locale, in: snapshot) }.value
                }),
            accounts: { await process.listedAccounts() },
            signOutNotices: { await process.signOutNotices() },
            signOutNoticeAction: { account, kind in await SignOutNoticeActions.act(on: account, kind: kind, journal: process.runtime.journal) },
            refreshAccounts: { [weak self] in await self?.accountsChanged(process) ?? .unreadable },
            openSession: { [weak self] account in await self?.openSession(for: account) },
            addAccount: { [weak self, weak window] in
                if let self, let window {
                    self.presentSignIn(process, in: window, addingAccount: true)
                }
            },
            addAccountFromSettings: { [weak self, weak window] in
                if let self, let window {
                    self.presentSignIn(process, in: window, addingAccount: true, on: window.settings?.window)
                }
            },
            leaveAccount: { [weak self] account, departure in
                // The account's calls are ended and their hang-ups sent, or given up at the bound, before the departure
                // starts: once it has started nothing sends for the account again.
                if let calls = self?.sessions[account]?.calls {
                    _ = await AccountCalls.hangUp([calls], waitingAtMost: AccountCalls.departureHangUpBound)
                }
                return await SettingsDeparture.leave(account, as: departure, runtime: process.runtime)
            },
            guestRemoval: { account in await process.runtime.guestRemoval().confirmation(of: account) },
            departures: departures, guestUpgrades: upgrades,
            upgradeGuest: { account, password, stages in
                await process.runtime.guestUpgrade(authenticator: authenticator).attempt(account, password: password, responder: stages)
            })
        let tile: any DockTileShowing =
            switch parts.presentation {
            case .onScreen: SystemDockTile()
            case .offscreen: RecordedDockTile()
            }
        let dock = DockController(process: process, window: window, tile: tile, locale: parts.locale)
        self.dock = dock
        window.dock = dock
    }

    /// The window's way to another account (a notification's click, a link, the Dock, the account menu): its session,
    /// opened once, for an account the registry lists as signed in now; an account signed out or removed is refused and
    /// its cached session dropped, so nothing of it is shown again whatever named it.
    ///
    /// A registry that cannot be read decides nothing: the session, if one is open, is kept, and the window says the
    /// accounts cannot be read now (`accountsUnreadable`), never that the account was signed out.
    private func opening(for account: AccountKey) async -> AccountOpening {
        guard let process else {
            return .unreadable
        }
        switch await listing(of: account, in: process) {
        case .listed:
            break
        case .notListed:
            dropSession(of: account)
            return .notSignedIn
        case .unreadable:
            return .accountsUnreadable
        }
        return await openingSession(for: account)
    }

    /// Whether the registry lists `account` as signed in now (`AppProcess.signedInAccounts()`); a registry that cannot
    /// be read is said so (and counted in `unreadableRegistryReads`), never read as an account that left.
    ///
    /// The read is ordered with the reads whose rows the window takes (`RegistryReadOrder`): when a read that started
    /// after it was applied before it ended (a change that saw the account leave), the window's rows, the newest
    /// applied, decide instead of this read's, which may still list an account that has left since; otherwise the
    /// opening would give a departed account a session and a live scope again.
    private func listing(of account: AccountKey, in process: AppProcess) async -> RegistryListing {
        let read = accountReads.begin()
        var rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await process.signedInAccounts()
        } catch {
            unreadableRegistryReads += 1
            Log.ui.error("the registry could not be read to open an account: \(cases: error)")
            return .unreadable
        }
        await accountListed(account)
        if accountReads.isSuperseded(read), let window {
            Log.ui.notice("a registry read that ended after a newer one was applied was taken from the window's rows")
            rows = window.signedInAccounts
        }
        guard let row = rows.first(where: { $0.key == account }) else {
            return .notListed
        }
        return .listed(row, among: rows)
    }

    /// The session of `account`, opened once and not shown (Settings opens the panes of an account the window does not
    /// show this way): its surface over the process, its relay started in the running group, the freshness board seeded
    /// from its store before any of its models reads it, and its next call's camera the one Settings pinned. Its drafts
    /// are sealed with its own key (`AppProcess.drafts`), whichever account the window shows. Only an account the registry
    /// lists as signed in has a session: a cached one of an account that left is dropped, not returned. While
    /// the registry cannot be read, an open session is kept and returned and none is opened. A surface opened and not
    /// kept (the account left meanwhile, the registry could not be read again to confirm it, or another open of it
    /// finished first) is closed; a session is returned only while it is still kept, so one dropped during a wait is
    /// never handed back.
    private func openSession(for account: AccountKey) async -> AccountSession? {
        guard case .opened(let session) = await openingSession(for: account) else {
            return nil
        }
        return session
    }

    /// `openSession(for:)`, saying why there is no session: the account is not signed in (`notSignedIn`), the registry
    /// cannot be read and no session of the account is open (`accountsUnreadable`), or its store cannot be read now
    /// (`unreadable`).
    private func openingSession(for account: AccountKey) async -> AccountOpening {
        guard let process, let window, let sessionParts, let bannerActions else {
            return .unreadable
        }
        let row: RegisteredAccount
        var rows: [RegisteredAccount]
        switch await listing(of: account, in: process) {
        case .listed(let listed, let all):
            row = listed
            rows = all
        case .notListed:
            dropSession(of: account)
            return .notSignedIn
        case .unreadable:
            return sessions[account].map { .opened($0) } ?? .accountsUnreadable
        }
        if let open = sessions[account] {
            return .opened(open)
        }
        let surface: AccountSurface
        switch await AccountSurface.open(row, process: process) {
        case .opened(let opened):
            surface = opened
        case .busy:
            return .busy
        case .unavailable:
            return .unreadable
        }
        await Self.seedFreshness(of: surface, on: process.freshness)
        // The conversation the window opens leaves out its hidden activity lines from its first frame (DESIGN 3.8.8.7).
        let activityLines = await SessionActivityLines.firstRead(surface.readers)
        let services = window.services(
            drafts: process.drafts, selection: SelectionStore(database: process.uiState.database),
            freshness: process.freshness)
        let start = await CallIntake.start(of: surface.readers)
        // The app's start as the machine's clock stamps it, taken before the first frame and read from no store: the
        // calls that ring at launch show in the app once a sync response received after it is applied (`LaunchRings`).
        let started = process.environment.machine.stamp(process.environment.time.continuousNow)
        await surfaceOpened(account)
        // The account may have left, or another open of it finished, while this surface opened: the registry is read
        // again, and then the sessions, after the last wait, so neither can change between the check and keeping it. A
        // registry that cannot be read now does not confirm the account: the surface is closed and none is kept. Closing
        // it waits, so the sessions are read again after the close: one kept meanwhile is returned, one dropped meanwhile
        // (the account left) is not.
        switch await listing(of: account, in: process) {
        case .listed(_, let all):
            rows = all
        case .notListed:
            Log.ui.notice("an account left while its session opened; its surface was closed")
            await surface.close()
            dropSession(of: account)
            return .notSignedIn
        case .unreadable:
            Log.ui.notice("the registry could not be read once an account's surface opened; its surface was closed")
            await surface.close()
            return sessions[account].map { .opened($0) } ?? .accountsUnreadable
        }
        if sessions[account] != nil {
            await surface.close()
            await surfaceDiscarded(account)
            return sessions[account].map { .opened($0) } ?? .notSignedIn
        }
        let capabilities = LiveCapabilities(
            AccountCapabilities(
                access: surface.account.access, versions: surface.serverFacts.values.versions, policy: AccountManagementPolicy(surface.serverFacts)))
        let calls = AccountCalls(
            surface: surface, media: parts.calls.media(), cameras: parts.capture.cameras, display: parts.callDisplay, activity: parts.appActivity, time: process.environment.time,
            sender: process.environment.network.sender, networkChanges: process.environment.network.changes, recording: parts.recording,
            start: start, started: started, capabilities: capabilities,
            poster: services.poster, captureAccess: parts.capture.access,
            chooseCamera: { [weak window] choice in window?.selectCallCamera(choice) })
        calls.devices.select(MainWindowController.cameraChoice(parts.preferences.pinnedCamera))
        calls.signedInAccounts = rows.count
        let session = AccountSession(
            surface: surface, services: services, calls: calls, capabilities: capabilities,
            context: SessionContext(settings: sessionParts.settings, health: sessionParts.health, bannerActions: bannerActions),
            activityLines: activityLines)
        window.attach(session)
        sessions[account] = session
        if firstFrameDrawn {
            session.startWatching()
        }
        if case .running = phase {
            session.startFollowingOwnName()
        }
        let stop = WakeSignal()
        helperStops[account] = stop
        helperStarts.yield(
            AccountHelpers(
                relay: surface.relay, calls: calls.runner, media: surface.media, stop: stop,
                live: process.environment.resources.counter(Self.liveHelpers)))
        return .opened(session)
    }

    /// Seeds `board` with what `surface`'s store alone shows (DC 6.3, STARTUP-06; CR-W13-164), read before the first
    /// frame: `catchingUp` for a store that was loaded, so the window never shows stored data as current before the
    /// account's runtime has heard from the server, and `neverLoaded` before the first sync. The seed never replaces
    /// what the runtime already reported (`FreshnessBoard.seed(_:for:)`). A store that cannot be read now leaves the
    /// board as it is: `neverLoaded` until the runtime reports.
    private static func seedFreshness(of surface: AccountSurface, on board: FreshnessBoard) async {
        do throws(StoreFailure) {
            board.seed(try await StoredStream.read(from: surface.readers), for: surface.key)
        } catch {
            Log.launch.error("the stored stream could not be read for the freshness board: \(cases: error)")
        }
    }

    /// A suite bundle's call (ES-S5): a voice call in the room the suite names, of the shown account, once that room is
    /// a one-to-one room in the store.
    private func placeSuiteCall(in window: MainWindowController) {
        guard case .voice(let room) = suiteCall, let session = window.session else {
            return
        }
        let calls = session.calls
        let feed = session.surface.feed
        suiteTasks.spawn {
            guard await calls.peerOnceOneToOne(in: room, feed: feed) != nil else {
                return
            }
            let outcome = await calls.start(.voice, in: room)
            Log.voip.notice("the suite's call: \(cases: outcome)")
        }
    }

    /// A bench bundle's scenario (ES-S4): driven in the window once the runtime runs; its result ends the app.
    private func driveScenario(in window: MainWindowController, process: AppProcess) {
        guard case .drive(let name, let recording, let meter, let pacing, let readings, let attendance) = scenario else {
            return
        }
        let driver = PerfScenarioDriver(
            window: window, meter: meter, time: process.environment.time, readings: readings, pacing: pacing, attendance: attendance)
        let form = signIn?.model
        suiteTasks.spawn {
            recording.complete(await driver.run(name, signIn: form, root: recording.root))
        }
    }

    /// Waits for the first display refresh that shows the window's launch content; returns the rooms shown. The wait
    /// also ends, without a refresh, `firstFrameDeadline` after it began (a window no display shows gets none) and when
    /// the app quits during its launch (`quit()`).
    private func firstFrame(in window: MainWindowController) async -> Int {
        let interval = interval
        let clock = OpenedClock.continuous(of: parts.time)
        let rooms = await TrackedContinuation.wait { (resumer: TrackedResumer<Int, Never>) in
            let gate = FirstFrameGate(scheduler: window.scheduler, interval: interval, readiness: { window.firstFrameReadiness }) { rooms in
                resumer.resume(returning: rooms)
            }
            launchGate = gate
            gate.arm()
            launchDeadline.spawn { [weak gate] in
                do throws(CancellationError) {
                    try await clock.sleep(for: Self.firstFrameDeadline)
                } catch {
                    return
                }
                guard let gate, !gate.hasFired else {
                    return
                }
                Log.launch.notice("no display refresh showed the launch content in time; the runtime starts without it")
                gate.fireWithoutFrame()
            }
        }
        launchGate = nil
        launchDeadline.cancelAll()
        return rooms
    }

    /// Rewrites the connected programs' approvals stored in their older form into the form this build writes, beside the
    /// runtime's start and before any pass of the background part's registration, which waits for it (agent access 4.2;
    /// `AccessGrantWriter.resealFirstForm`; `RegistrationRuns`): an older build's background
    /// part still running after an update then acts for none of them on the older form's "don't ask". It runs at every
    /// launch and rewrites nothing once every approval is in the new form; one it cannot rewrite now (a locked sealing
    /// key) is tried again at the next launch, and the import gate refuses that program's unapproved commands meanwhile.
    private static func resealOldApprovals(of process: AppProcess) async {
        let registry: AgentAccessRegistry
        do {
            registry = try await AgentAccessRegistry.open(process.system.paths, profile: .app)
        } catch {
            Log.launch.error("the program approvals could not be opened to bring them to this build's form: \(cases: error)")
            return
        }
        let writer = AccessGrantWriter(
            registry: registry, anchor: KeychainGrantAnchorWriter(backend: process.system.keychain, item: process.system.namespace.grantAnchorItem),
            sealing: CustodianAccessSealing(custodian: process.environment.custodian), signals: process.signals)
        do {
            try await writer.repairAnchor()
        } catch {
            Log.launch.error("an interrupted program approval could not be finished: \(cases: error)")
        }
        do {
            let rewritten = try await writer.resealFirstForm()
            if rewritten > 0 {
                Log.launch.notice("\(rewritten, privacy: .public) program approval(s) rewritten in this build's form, every ask on")
            }
        } catch {
            Log.launch.error("the program approvals could not be brought to this build's form: \(cases: error)")
        }
    }

    /// Runs the runtime and the parts beside it until the runtime ended after a quit.
    private func runRuntime(_ process: AppProcess, receipts: ReceiptGateDriver) async {
        let helpers = helpers
        let queue = queue
        let signals = process.signals.incoming()
        let registrar = Self.registrar(of: process)
        let activity = process.environment.time.activity
        // Beside the runtime, never in front of it: only the background part's registration waits for the rewrite, its
        // passes held until the rewrite opens them.
        let registrations = registrar.map { RegistrationRuns(registrar: $0, activity: activity, open: false) }
        _ = activity.root("app.resealApprovals") {
            await Self.resealOldApprovals(of: process)
            registrations?.open()
        }
        await withTrackedTaskGroup(in: activity, of: RuntimeChild.self) { group in
            group.addTask("app.runtime") {
                await process.runtime.run()
                return .runtime
            }
            group.addTask("app.helpers") {
                await withTrackedDiscardingTaskGroup(in: activity) { started in
                    for await helper in helpers {
                        started.addTask("app.helper") { await helper.run() }
                    }
                }
                return .helper
            }
            group.addTask("app.receipts") {
                await receipts.run()
                return .helper
            }
            group.addTask("app.restrictions") {
                await process.followRestrictions()
                return .helper
            }
            group.addTask("app.signals") {
                for await signal in signals {
                    switch signal {
                    case .activationRequested:
                        await queue.checkRequests()
                    case .accountsChanged:
                        registrations?.request()
                        await self.accountsChanged(process)
                    case .agentStatusChanged:
                        registrations?.request()
                        await self.agentStatusChanged()
                    case .quitRequested:
                        await self.quitPassedOn()
                    case .storeCommitted, .ownershipReleased, .commandsSubmitted, .yieldRequested, .sealingAccessRequested, .logExportRequested, .logExportWritten,
                        .agentAccessChanged:
                        break
                    }
                }
                return .helper
            }
            if let registrar, let agent = agentStatus {
                let states = await registrar.states()
                group.addTask("app.agentStates") {
                    for await state in states {
                        agent.record(state)
                    }
                    return .helper
                }
                registrations?.request()
            }
            while let child = await group.next() {
                if case .runtime = child {
                    break
                }
            }
            registrations?.stopAll()
            helperStarts.finish()
            group.cancelAll()
        }
    }

    /// The agent passed on a request to quit Fabric that reached it (`quitRequested`): AppKit is asked to quit as the
    /// Quit menu item asks it, so the delegate and the quit sheet decide as for any quit.
    private func quitPassedOn() {
        Log.launch.notice("the agent passed on a request to quit Fabric")
        parts.activator.requestQuit()
    }

    /// The agent's status, its activity or its requests changed (`agentStatusChanged`): an open Settings window reads
    /// agent access and the apps again, so the Agents row's count follows a request that arrives while Settings stays
    /// key on another pane (3.24's States table).
    private func agentStatusChanged() {
        window?.settings?.panes.readAgents()
    }

    /// The registry changed: every open session takes its row again, so a guest's upgrade (its access becoming
    /// `member`) changes what the window offers at once (ES 1.4.7, ES 1.8.11's "Capabilities" row), and each account's
    /// calls learn how many accounts are signed in (the ring mirror names the account with two or more, 3.25.3).
    ///
    /// A registry that cannot be read changes nothing: every session stays and the window keeps the accounts it listed,
    /// so no signed-in account is taken for signed out; the registry is read again at its next change or the app's next
    /// activation. When the window said the accounts cannot be read, it now shows what it waited to show.
    ///
    /// Reads can end out of order (an activation's beside a change's): rows of a read that started before the last one
    /// applied are ignored, so an older read never lists again an account a newer one saw leave. Returns whether the
    /// registry could be read.
    @discardableResult
    private func accountsChanged(_ process: AppProcess) async -> AccountsRefresh {
        let read = accountReads.begin()
        await accountsReading()
        let registered: [RegisteredAccount]
        do throws(RegistryFailure) {
            registered = try await process.registry.accounts()
        } catch {
            unreadableRegistryReads += 1
            accountReads.failed(read)
            Log.ui.error("the registry could not be read after it changed: \(cases: error)")
            return .unreadable
        }
        await accountsRead()
        guard accountReads.apply(read) else {
            Log.ui.notice("a registry read that ended after a newer one was applied was ignored")
            return .read
        }
        let previous = window?.signedInAccounts ?? []
        let rows = take(registered)
        if let awaited = awaitingAccounts, let window {
            awaitingAccounts = nil
            await showAwaited(awaited, of: rows, process, in: window)
        } else {
            await followDeparture(from: previous, to: rows, process)
        }
        window?.accountsChanged()
        window?.settings?.showAccounts()
        return .read
    }

    /// Takes `registered`, the registry's rows of the read just applied (a change's or the sign-in's), and returns its
    /// signed-in accounts: the conversations' switches of every account not signed in or signing in go
    /// (`ConversationPreferences.keep(stages:)`), the window lists the signed-in accounts, the session of every other
    /// account is dropped, the UI scope of every other account torn down and the Dock told (`accountsLeft(keeping:)`,
    /// which also gives the Dock back an account an older read left out), and every open session takes its row and the
    /// count of signed-in accounts.
    private func take(_ registered: [RegisteredAccount]) -> [RegisteredAccount] {
        window?.explainRetiredReauthentication(in: registered)
        forgetDeparted(Dictionary(registered.map { ($0.key, $0.stage) }) { first, _ in first })
        let rows = AppProcess.signedIn(registered)
        window?.signedInAccounts = rows
        let remaining = Set(rows.map(\.key))
        for account in sessions.keys where !remaining.contains(account) {
            dropSession(of: account)
        }
        window?.accountsLeft(keeping: remaining)
        for row in rows {
            sessions[row.key]?.accountChanged(row)
        }
        for session in sessions.values {
            session.calls.signedInAccounts = rows.count
        }
        return rows
    }

    /// Forgets what this Mac keeps outside the account stores for every account `stages` (a registry read's rows) does
    /// not list as signed in or signing in, an account that left: its conversations' switches and Settings' tab and row
    /// in user defaults, and its drafts and last selection in `ui.sqlite`, each of which names its rooms (EI 1.11: nothing
    /// of an account that left stays on this Mac). The writes to `ui.sqlite` run beside the window, among the departures.
    private func forgetDeparted(_ stages: [AccountKey: AccountStage]) {
        parts.conversations.keep(stages: stages)
        let kept = ConversationPreferences.keptAccounts(stages)
        parts.preferences.settingsMemory.keepOnly(kept)
        guard let process else {
            return
        }
        let drafts = process.drafts
        let selection = SelectionStore(database: process.uiState.database)
        departures.spawn {
            do {
                try await drafts.keepOnly(kept)
                try await selection.keepOnly(kept)
            } catch {
                Log.ui.error("the UI state of an account that left could not be removed: \(cases: error)")
            }
        }
    }

    /// At launch, forgets what this Mac keeps outside the account stores for every account that left while the app was
    /// closed (the background part finished its sign-out): the registry's rows with their stages are read once, beside
    /// the launch, and `forgetDeparted(_:)` applies them. A registry that cannot be read forgets nothing.
    private func forgetDepartedAtLaunch(_ process: AppProcess) {
        departures.spawn { [weak self] in
            do throws(RegistryFailure) {
                let registered = try await process.registry.accounts()
                self?.forgetDeparted(Dictionary(registered.map { ($0.key, $0.stage) }) { first, _ in first })
            } catch {
                Log.launch.error("the registry could not be read to forget the accounts that left: \(cases: error)")
            }
        }
    }

    /// The registry can be read again after the window said it cannot: the window shows the account it waited for (the
    /// sign-in's, which then counts as shown after its sign-in), if it is still signed in, or else the content of the
    /// signed-in `rows`.
    private func showAwaited(_ awaited: AwaitedContent, of rows: [RegisteredAccount], _ process: AppProcess, in window: MainWindowController) async {
        switch awaited {
        case .account(let account) where rows.contains(where: { $0.key == account }):
            if let session = await show(account, of: rows, in: window, awaiting: awaited) {
                parts.recording.record(.signedIn(account, session.surface.account.deviceId))
            }
        case .account, .launchContent:
            await showContent(of: rows, process, in: window)
        }
    }

    /// Forgets the session of `account`, which is no longer signed in (signed out or removed, 3.19): its composers stop
    /// announcing typing, and its UI scope is torn down (`MainWindowController.forget(_:)`), so every window, sheet,
    /// panel, alert and question of it goes at once, its Quick Look and player windows (each releasing its
    /// decrypted file; a file still being fetched opens none), View Source windows, forms, verification window, details,
    /// call window and ring mirror included, its work in flight is cancelled, and what would still open is refused; the
    /// window forgets its Back and Forward history and, when it showed the account, stops showing it. No navigation,
    /// Settings pane or window list reaches it again. Then its calls are hung up, its helpers (the relay, the call work,
    /// the media) stop and its surface closes, so a later open of the account starts all of them once again rather than
    /// beside the old ones. The window moves on to the next account in `followDeparture`.
    private func dropSession(of account: AccountKey) {
        guard let session = sessions.removeValue(forKey: account) else {
            return
        }
        session.composing.releaseAll()
        if let window {
            window.forget(session)
        } else {
            session.stopFollowing()
            session.ui.tearDown()
        }
        let calls = session.calls
        let stop = helperStops.removeValue(forKey: account)
        let surface = session.surface
        departures.spawn {
            await calls.hangUpAll()
            stop?.notify()
            await surface.close()
        }
        Log.ui.notice("the session of an account that is no longer signed in was dropped")
    }

    /// The account the window shows is no longer signed in (signed out or removed, 3.19): the window switches to the next
    /// account in the menu's order (the one after it, else the one before it), or to the sign-in when none is left.
    private func followDeparture(from previous: [RegisteredAccount], to rows: [RegisteredAccount], _ process: AppProcess) async {
        guard let window, let shown = window.session?.surface.key ?? window.storePageAccount ?? window.departedShownAccount,
            !rows.contains(where: { $0.key == shown }), let index = previous.firstIndex(where: { $0.key == shown })
        else {
            return
        }
        let remaining = Set(rows.map(\.key))
        let after = previous[(index + 1)...].first { remaining.contains($0.key) }
        let before = previous[..<index].last { remaining.contains($0.key) }
        guard let next = after ?? before ?? rows.first else {
            presentSignIn(process, in: window)
            return
        }
        _ = await show(next.key, of: rows, in: window, awaiting: .launchContent)
    }

    /// The agent registrar of `process`, unless registration is skipped.
    private static func registrar(of process: AppProcess) -> AgentRegistrar? {
        guard case .reconcile(let registration, let own) = process.system.registration else {
            return nil
        }
        return AgentRegistrar(
            registration: registration, preferences: process.preferences, accounts: process.registry, agentStatus: process.agentStore,
            probe: process.system.probe, own: own, time: process.system.time,
            installed: BundleInstalledBuild(bundle: .main))
    }
}

/// The work of an opened account that runs beside the runtime: its feed relay, its calls and its media repository, until
/// the account leaves (`stop`) or the app quits.
nonisolated private struct AccountHelpers: Sendable {
    /// The account's feed relay.
    let relay: AccountFeedRelay
    /// The account's call work.
    let calls: AccountCallRunner
    /// The account's media fetches, decodes and cache upkeep, and its following of the stored server facts.
    let media: AccountMedia
    /// Notified when the account's session is dropped.
    let stop: WakeSignal
    /// `app.accountHelpers`, where the helpers count while they run.
    let live: LiveCounter

    /// Runs the three until `stop` is notified or the calling task is cancelled, each a tracked child (backbone 3.7);
    /// one that ends by itself leaves the others running.
    func run() async {
        live.opened()
        defer { live.closed() }
        let relay = relay
        let calls = calls
        let media = media
        let stop = stop
        await withTrackedTaskGroup(in: Activity.current, of: HelperEnd.self) { group in
            group.addTask("app.helper.relay") {
                await relay.run()
                return .ended
            }
            group.addTask("app.helper.calls") {
                await calls.run()
                return .ended
            }
            group.addTask("app.helper.media") {
                await media.run(memoryPressure: MemoryPressureFeed.system())
                return .ended
            }
            group.addTask("app.helper.stop") {
                await stop.wait(since: 0)
                return .stopped
            }
            while let end = await group.next() {
                if case .stopped = end {
                    break
                }
            }
            group.cancelAll()
        }
    }
}

/// Opening runs independently of the main actor. Even when the shell is slow to appear, a
/// newer schema must be detected before opening a writer or changing any files.
nonisolated private enum StoreOpening: Sendable {
    case opened(AppProcess)
    case newer(NewerStoreFile, SchemaVersion)
    case failed(AppCompositionFailure)

    static func start(_ system: AppSystem) -> Task<StoreOpening, Never> {
        system.time.activity.root("app.openStores", priority: .userInitiated) {
            if case .newer(let file, let version) = await NewerStoreCheck.survey(system.paths, profile: .app) {
                return .newer(file, version)
            }
            do throws(AppCompositionFailure) {
                return .opened(try await AppProcess.open(system))
            } catch {
                return .failed(error)
            }
        }
    }
}

/// How a child of an account's helpers ended.
nonisolated private enum HelperEnd: Sendable {
    /// The account's stop was notified, or the helpers were cancelled.
    case stopped
    /// A helper's own work ended.
    case ended
}

/// What the window shows once the registry can be read again.
nonisolated private enum AwaitedContent: Sendable, Equatable {
    /// What a launch shows: the last selection's account and room, the first account, or the sign-in.
    case launchContent
    /// This account, which the sign-in just created.
    case account(AccountKey)
}

/// The order of the registry reads whose rows the window takes (DESIGN.md 3.19): each read is numbered as it starts,
/// and rows of a read that started before the last one applied are not applied, so two reads that end out of order (an
/// activation's beside a change's) never give an account the newer one saw leave its rows and its UI scope again. The
/// reads an opening makes to check one account are numbered too, and one that a newer applied read overtook defers to
/// the window's rows (`isSuperseded(_:)`). It also keeps whether a read failed after the last one applied, which the
/// next activation reads again for.
nonisolated struct RegistryReadOrder: Sendable, Equatable {
    /// The number of the last read started.
    private var started = 0
    /// The number of the last read whose rows were applied.
    private var applied = 0
    /// The number of the newest read that failed.
    private var failedRead = 0

    /// No read yet.
    init() {}

    /// Whether a read failed after the last one applied: a change it would have shown (a departure) is still to be
    /// followed.
    var needsReading: Bool {
        failedRead > applied
    }

    /// Numbers a read that starts now.
    mutating func begin() -> Int {
        started += 1
        return started
    }

    /// Whether a read that started after `read` was applied already: `read`'s rows are older than the window's, and an
    /// account they list may have left since. A read that is never applied (an opening's check of one account) asks
    /// this instead of `apply(_:)`.
    func isSuperseded(_ read: Int) -> Bool {
        applied > read
    }

    /// Whether the rows of `read` apply: false when a read that started after it was applied already.
    mutating func apply(_ read: Int) -> Bool {
        guard read > applied else {
            return false
        }
        applied = read
        return true
    }

    /// `read` failed.
    mutating func failed(_ read: Int) {
        failedRead = max(failedRead, read)
    }
}

/// What the registry says of one account now.
nonisolated private enum RegistryListing: Sendable {
    /// Signed in, with every signed-in account in registry order.
    case listed(RegisteredAccount, among: [RegisteredAccount])
    /// Not signed in: signed out, removed, or still being signed out.
    case notListed
    /// The registry cannot be read now.
    case unreadable
}

/// Where the composition stands.
nonisolated package enum CompositionPhase: Sendable, Equatable {
    /// Opening stores and drawing the first frame.
    case launching
    /// The runtime runs.
    case running
    /// The app quits: every account is yielding, or the launch ends without starting the runtime.
    case quitting
    /// The runtime ended.
    case ended
    /// The process could not be composed; the window says so.
    case failed
}

/// How `AppComposition.run(_:)` ended.
nonisolated package enum AppRunEnd: Sendable, Equatable {
    /// The runtime ended after a quit: the app terminates.
    case quit
    /// The process could not be composed: the window shows why and stays until the user quits.
    case notComposed
}

/// The account-independent parts every account session's Settings, health banner and re-authentication share.
private struct SessionParts {
    /// The Settings panes' parts.
    let settings: SettingsContext
    /// The health banners' facts.
    let health: HealthInputs
    /// What re-authentication runs through.
    let reauthentication: ReauthenticationParts
}

/// Whether the app became active before the runtime ran.
nonisolated private enum EarlyActivation: Sendable, Equatable {
    /// No activation waits for the runtime.
    case none
    /// The app became active during the launch; the runtime hears it when it starts.
    case heard
}


extension AppComposition {
    /// The acts the person confirmed that every account's window scope is still recording (`AccountUIScope.record`),
    /// which Quit asks about first (`QuitPreparing`).
    package func confirmedActsBeingSaved() -> Int {
        sessions.values.map { $0.ui.recordsInProgress }.reduce(0, +)
    }
}

/// What a quit request found.
nonisolated package enum QuitProgress: Sendable, Equatable {
    /// No runtime runs: the app can terminate now.
    case nothingToStop
    /// The runtime is stopping; `run(_:)` returns when every lease ended.
    case stopping
}

/// How a child of the running group ended.
nonisolated private enum RuntimeChild: Sendable {
    /// The runtime, after a quit.
    case runtime
    /// Anything else.
    case helper
}

/// The agent registrar's passes the app asks for (PN 1.2.3): at the runtime's start and at each `accountsChanged` and
/// `agentStatusChanged`. Each is a tracked task of the process's activity of its own, outside the runtime's task group,
/// so the quit never waits on one: `stopAll()` cancels them and asks for no more, and a launchd or Service Management
/// call in flight at that moment (a removal launchd answers only once the agent exited, up to 20 s) goes on in launchd's
/// hands while the app ends. The registrar runs them one at a time and answers each request with a pass that started
/// after it, so requests made together cost one more pass. The next launch's first pass reconciles whatever a cut call
/// left: an item still registered that is not wanted is removed, one that is wanted and missing is registered.
nonisolated final class RegistrationRuns: Sendable {
    /// One pass: the registrar's reconciliation, logged.
    private let pass: @Sendable () async -> Void
    /// Where the passes run.
    private let activity: Activity
    /// The passes not yet ended, and whether the app stopped asking.
    private let state = Mutex(RegistrationRunsState())

    /// Passes of `registrar` as tasks of `activity`; closed (`open: false`), requests start nothing until `open()`.
    convenience init(registrar: AgentRegistrar, activity: Activity, open: Bool = true) {
        self.init(activity: activity, open: open) { await registrar.reconcileLogging() }
    }

    /// Passes running `pass` as tasks of `activity`; closed, requests start nothing until `open()`.
    init(activity: Activity, open: Bool, pass: @escaping @Sendable () async -> Void) {
        self.pass = pass
        self.activity = activity
        state.withLock { $0.closed = !open }
    }

    /// Lets passes run: the launch's rewrite of older approvals ended, so this build's background part is never
    /// registered while an approval is still in the form an older build reads as asking nothing. A request made while
    /// closed starts its pass now.
    func open() {
        let asked = state.withLock { runs -> Bool in
            runs.closed = false
            defer { runs.askedWhileClosed = false }
            return runs.askedWhileClosed
        }
        if asked {
            request()
        }
    }

    /// Asks for one more pass, unless the app is quitting.
    func request() {
        let pass = pass
        let activity = activity
        state.withLock { runs in
            guard !runs.stopped else {
                return
            }
            guard !runs.closed else {
                runs.askedWhileClosed = true
                return
            }
            runs.last &+= 1
            let number = runs.last
            runs.tasks[number] = activity.root("app.agentReconcile") { [self] in
                await pass()
                ended(number)
            }
        }
    }

    /// The pass `number` ended.
    private func ended(_ number: UInt64) {
        state.withLock { _ = $0.tasks.removeValue(forKey: number) }
    }

    /// The app quits: every pass is cancelled and none is waited for; no pass starts after this.
    func stopAll() {
        let running = state.withLock { runs -> [Task<Void, Never>] in
            runs.stopped = true
            defer { runs.tasks = [:] }
            return Array(runs.tasks.values)
        }
        running.forEach { $0.cancel() }
    }

    /// The passes not yet ended (tests and diagnostics).
    var running: Int {
        state.withLock { $0.tasks.count }
    }
}

/// What `RegistrationRuns` keeps.
nonisolated private struct RegistrationRunsState {
    /// The passes not yet ended, by number.
    var tasks: [UInt64: Task<Void, Never>] = [:]
    /// The last number given.
    var last: UInt64 = 0
    /// Whether the app stopped asking.
    var stopped = false
    /// Whether passes wait for `open()`.
    var closed = false
    /// Whether a pass was asked for while closed.
    var askedWhileClosed = false
}

/// The app's use of the registrar: reconciliation whose outcome is logged, never thrown into the run.
extension AgentRegistrar {
    /// Reconciles once, logging the state reached or the failure (PN 1.2.3; its banner is the registrar's state).
    func reconcileLogging() async {
        do {
            let state = try await reconcile()
            Log.platform.notice("agent registration: \(cases: state)")
        } catch .cancelled {
            Log.platform.notice("agent registration stopped with its task; the background item stays as it was")
        } catch {
            Log.platform.error("agent registration failed: \(cases: error)")
        }
    }
}
