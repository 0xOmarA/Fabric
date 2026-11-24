package import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricNotify
package import FabricPlatform
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricUI
internal import os

/// PN's quit sheet (PN 1.10.4, ES 1.8.11): before the app quits, every account whose notifications arrive while Fabric
/// is open and would stop once it is closed (`QuitConcern.problem`: `onlyWhileOpen`, with the registrar's finding) is
/// named with its reason; the user fixes the most important reason instead of quitting, or quits anyway, silencing the
/// reasons ticked "Don't ask again". Nothing is asked while the runtime does not run, when the system ends the session
/// (log out, restart, shut down: `QuitRequest.sessionEnds`), or when no account has a reason the user has not silenced.
/// An account that gets no notifications even while Fabric is open (no permission to notify, a session that ended)
/// loses nothing by quitting and is not named; nor is the agent while the registrar is still starting or checking it.
///
/// The alert names accounts and its fix acts for them, so it is registered with the UI scope of every account it names:
/// when one of them leaves while it shows, it is taken down and asked again about the accounts that remain (or not at
/// all when none of them has a reason left). It names only accounts the window still lists as signed in (whose scope
/// is live), and an account that left while the alert was being prepared (between the registry's read and the alert)
/// has a dead scope, which refuses the alert before it shows: it is prepared again about the accounts that remain.
extension AppComposition {
    /// The longest the quit question's facts (the registry's accounts, each account's notification state) are read
    /// before the app quits without asking: a question it cannot prepare is not asked, and the quit is not held up.
    package static let quitQuestionReadBound = Duration.seconds(2)

    /// Asks whether to quit, when quitting would leave an account's notifications worse; returns how to go on. The end
    /// of the session (`request` is `sessionEnds`: log out, restart, shut down) is never asked about: nobody could answer
    /// in time, and a sheet would hold the session's end up.
    package func confirmQuit(_ request: TerminationRequest = .quitFabric) async -> QuitConfirmation {
        guard case .quitFabric = request else {
            Log.platform.notice("the session ends; the app quits without asking")
            return .quit
        }
        guard case .running = phase, let process, let window, let agentStatus, let bannerActions else {
            return .quit
        }
        while true {
            let suppression = parts.preferences.quitSuppression
            let read: @MainActor () async -> PreparedQuitQuestion = {
                let reading = await process.listedAccounts()
                let accounts = (reading.accounts ?? window.signedInAccounts).filter { window.scopes.admits($0.key) }
                let concerns = await Self.concerns(of: accounts, in: process, agent: agentStatus)
                let model = await QuitSheetModel.prepare(
                    concerns: concerns, suppression: suppression, signedInAccountCount: accounts.count, accountsUnreadable: reading.accounts == nil)
                return model.map(PreparedQuitQuestion.ask) ?? .nothingToAsk
            }
            let prepared = await BoundedWait.first(of: read, within: Self.quitQuestionReadBound, on: parts.time, orElse: .notReadInTime)
            let model: QuitSheetModel
            switch prepared {
            case .ask(let question):
                model = question
            case .nothingToAsk:
                return .quit
            case .notReadInTime:
                Log.platform.error("the quit question's facts were not read within its bound; the app quits without asking")
                return .quit
            }
            await quitPrepared()
            switch await window.askToQuit(model) {
            case .withdrawn:
                continue
            case .decided(.quit):
                return .quit
            case .decided(.fix(let button)):
                bannerActions.perform(button)
                return .stay
            case .decided(.cancel):
                return .stay
            }
        }
    }

    /// Hands every message box's text to the drafts before quitting and asks before a draft that cannot be saved is lost
    /// (`MainWindowController.keepDraftsBeforeQuit`); returns whether to go on quitting. The end of the session asks
    /// nothing.
    package func keepDraftsBeforeQuit(_ request: TerminationRequest = .quitFabric) async -> Bool {
        guard let window else {
            return true
        }
        let asking: Bool =
            switch request {
            case .quitFabric: true
            case .sessionEnds: false
            }
        return await window.keepDraftsBeforeQuit(asking: asking)
    }

    /// The notification state of each of `accounts`: the registry's signed-in accounts, or while the registry cannot be
    /// read the ones the window read last, never none.
    private static func concerns(of accounts: [RegisteredAccount], in process: AppProcess, agent: AgentStatusBoard) async -> [QuitConcern] {
        var concerns: [QuitConcern] = []
        for account in accounts {
            guard case .readers(let readers) = await process.runtime.accounts.readers(for: account.key) else {
                Log.platform.notice("an account's store could not be read for the quit sheet")
                continue
            }
            let facts = NotificationFacts(
                user: account.userId, account: account.key, readers: readers, board: process.environment.board, preferences: process.preferences,
                agent: agent)
            guard case .read(let snapshot) = await facts.snapshot() else {
                continue
            }
            let registration: RegistrationProgress = snapshot.agent == .waitingForHelper ? .inProgress : .settled
            concerns.append(QuitConcern(account: account.key, name: account.userId.rawValue, state: snapshot.effective, registration: registration))
        }
        return concerns
    }
}

/// What the composition does for a quit before AppKit's own `terminate:` (`FabricApplication`).
extension AppComposition: QuitPreparing {
    /// The notification quit question, when it shows, comes to the front: its own window when it runs app-modal (no
    /// main window on screen), else the main window it is a sheet of; whether it shows.
    package func bringQuitQuestionForward() -> Bool {
        guard let window, let quit = window.quitAlert else {
            return false
        }
        if quit.hasWindow, NSApp?.modalWindow === quit.window {
            quit.window.makeKeyAndOrderFront(nil)
        } else {
            window.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// Asks over `sheet` in the app's confirm dialog (DESIGN.md 3.30.4: Slack's confirm anatomy, Quit destructive, so only
    /// a deliberate click quits): what quitting loses there, in the form's own words when `sheet` is the window's form
    /// (`PresentedFormKind.lossAtQuit`), else the general sentence by the sheet's title.
    package func askToQuit(over sheet: NSWindow, answer: @escaping @MainActor (Bool) -> Void) {
        let loss: String? = if let form = window?.form, form.window === sheet { form.kind.lossAtQuit } else { nil }
        let question = Confirmation(
            message: AppCopy.quitWithSheetTitle, detail: loss ?? AppCopy.quitWithSheet(named: sheet.title), confirmTitle: AppCopy.quitWithSheetQuit,
            destructive: true)
        parts.prompts.confirm(question, on: sheet) { answer($0 == .confirmed) }
    }

    /// Asks on the main window whether to quit while a confirmed act is still being saved: "Quit Fabric?", that it may
    /// be lost and not sent, Cancel and Quit Anyway.
    package func askToQuitLosingActs(answer: @escaping @MainActor (Bool) -> Void) {
        parts.prompts.confirm(Self.quitLosingActsQuestion, on: window?.window) { answer($0 == .confirmed) }
    }

    /// The question about acts still being saved. Fabric's own prompt sheet asks it (`SheetPrompts`), whose confirming
    /// button refuses a click that only brings Fabric forward from another app, so Quit Anyway needs a deliberate click.
    package static let quitLosingActsQuestion = Confirmation(
        message: AppCopy.quitWithSheetTitle, detail: AppCopy.quitLosesConfirmedAct, confirmTitle: AppCopy.quitAnyway, destructive: true)

    /// The longest the quit waits for the records of acts the person confirmed (`AccountUIScope.recordsSettled`): a
    /// record is a write into the account's own store and ends in moments; one that cannot (a locked store, a full disk)
    /// does not hold the quit up past this bound, as the quit question's read does not (`quitQuestionReadBound`).
    package static let quitRecordBound = Duration.seconds(2)

    /// Takes down the window's sheets, forms and menus that lose nothing, or with `everything` all of them
    /// (`MainWindowController.clearForQuit(everything:)`).
    package func takeDownForQuit(everything: Bool) {
        window?.clearForQuit(everything: everything)
    }
}

/// What reading the quit question's facts gave.
enum PreparedQuitQuestion: Sendable {
    /// A question to ask.
    case ask(QuitSheetModel)
    /// No account has a reason the person has not silenced.
    case nothingToAsk
    /// The facts were not read within `AppComposition.quitQuestionReadBound`.
    case notReadInTime
}

/// A wait for work that may never end, ended by a bound on an injected clock (the quit's preparation: a registry or a
/// store whose read waits on an account changing hands must not hold a quit up).
enum BoundedWait {
    /// The value of `work`, or `fallback` once `bound` passed on `time`, whichever comes first. Work still running when
    /// the bound passes is cancelled and its value dropped.
    @MainActor
    static func first<Value: Sendable>(
        of work: @escaping @MainActor () async -> Value, within bound: Duration, on time: TimeSource, orElse fallback: Value
    ) async -> Value {
        let clock = OpenedClock.continuous(of: time)
        var tasks: [Task<Void, Never>] = []
        let value = await TrackedContinuation.wait { (resumer: TrackedResumer<Value, Never>) in
            let working: @MainActor () async -> Void = {
                resumer.resume(returning: await work())
            }
            let waiting: @MainActor () async -> Void = {
                do throws(CancellationError) {
                    try await clock.sleep(for: bound)
                } catch {
                    return
                }
                resumer.resume(returning: fallback)
            }
            tasks.append(time.activity.root("app.boundedWork", operation: working))
            tasks.append(time.activity.root("app.boundedWait", operation: waiting))
        }
        tasks.forEach { $0.cancel() }
        return value
    }
}

/// How the app goes on after the quit question.
nonisolated package enum QuitConfirmation: Sendable, Equatable {
    /// Quit.
    case quit
    /// Do not quit: the user chose to fix the reason.
    case stay
}

/// How the quit dialog ended.
nonisolated enum QuitAnswer: Sendable, Equatable {
    /// The user decided.
    case decided(QuitDecision)
    /// An account it named left while it showed: it was taken down, to be asked again about the accounts that remain.
    case withdrawn
}

/// An app-modal session begun on a run-loop turn of its own (2026-11-16, A13's finding applied to the quit question):
/// `NSApplication.runModal(for:)` spins the run loop until the session stops, and run inside a main-actor task (a job
/// of the main queue, which is serial) it let no other main-actor work run while it showed: the window, the sync's
/// results, and taking the question down when an account it names leaves all stood still until the person answered.
/// Begun from a block the run loop performs, the session's run loop drains the main queue as AppKit's own modal
/// sessions do. A session withdrawn before its turn comes (the person answered elsewhere, an account left) never begins.
///
/// ```swift
/// let modal = QuitModalStart()
/// modal.begin(on: RunLoopQuitTurn()) { NSApp.runModal(for: dialog) }
/// modal.withdraw()   // before the turn: nothing begins
/// ```
@MainActor
package final class QuitModalStart {
    /// Whether the session is no longer wanted.
    private var withdrawn = false

    /// A session not begun.
    package init() {}

    /// Runs `session` on a turn of `turn`, unless withdrawn first.
    package func begin(on turn: any QuitStarting, _ session: @escaping @MainActor () -> Void) {
        turn.start { [self] in
            guard !withdrawn else {
                return
            }
            session()
        }
    }

    /// The session is no longer wanted: a turn still to come begins nothing.
    package func withdraw() {
        withdrawn = true
    }
}

/// The quit dialog on the main window (DESIGN.md 3.30.4): Slack's confirm dialog as a sheet on the main window, or
/// app-modal with no window shown, centred on the display the run asks for (`WindowScreenPlacement.runModal(for:)`).
extension MainWindowController {
    /// Shows `model`'s dialog and returns the user's decision, or `withdrawn` when an account it names left meanwhile.
    /// The dialog is registered with the UI scope of every account it names before it shows; one of them leaving takes
    /// it down (its sheet ended, or its modal session stopped, as Cancel would) and decides nothing. An account that left
    /// before it shows has a dead scope, which refuses it: nothing shows and it is `withdrawn`.
    func askToQuit(_ model: QuitSheetModel) async -> QuitAnswer {
        statistics.quitSheets += 1
        clearForQuit(everything: false)
        let quit = QuitAlert(model: model)
        let withdrawal = QuitWithdrawal()
        let modal = QuitModalStart()
        let named: [AccountKey] = if case .asking(let content) = model.state { content.reasons.flatMap(\.accounts).map(\.account) } else { [] }
        let registrations = Set(named).map { account in
            accountScope(of: account).own(.quitQuestion) { [weak self, weak quit] in
                withdrawal.withdrawn = true
                modal.withdraw()
                model.cancel()
                if let quit {
                    self?.takeDown(quit)
                }
            }
        }
        defer {
            registrations.forEach { $0?.end() }
        }
        guard !registrations.contains(where: { $0 == nil }) else {
            return .withdrawn
        }
        quitSheet = model
        quitAlert = quit
        switch parts.presentation {
        case .onScreen:
            if let window, window.isVisible {
                parts.sheets.begin(quit.window, on: window)
            } else {
                // Shown centred on the display the run asks for before the session starts, so AppKit never shows it on
                // another display first; begun on a run-loop turn of its own, not inside this task, so the main actor's
                // work (the window, the sync's results, taking the question down when an account leaves) goes on while
                // it shows (`QuitModalStart`).
                let screen = parts.screen
                modal.begin(on: parts.modalTurn) { [weak quit] in
                    if let quit {
                        screen.runModal(for: quit.window)
                    }
                }
            }
        case .offscreen:
            quit.loadViewIfNeeded()
        }
        let decision = await QuitDecisionWait.decision(of: model)
        modal.withdraw()
        takeDown(quit)
        quitSheet = nil
        quitAlert = nil
        return withdrawal.withdrawn ? .withdrawn : .decided(decision)
    }

    /// Takes `quit`'s dialog off the screen: its app-modal session stops, or its sheet ends, queued or attached. A
    /// dialog never put in a window (offscreen) has nothing to take down.
    private func takeDown(_ quit: QuitAlert) {
        guard quit.hasWindow else {
            return
        }
        let shown = quit.window
        if let app = NSApp, app.modalWindow === shown {
            app.stopModal(withCode: .cancel)
            shown.orderOut(nil)
        } else if let window {
            AccountUIScope.end(shown, on: parts.sheets.holder(of: window))
        }
    }

    /// Quitting goes ahead of what the window shows (DESIGN.md 3.30.4): AppKit refuses `terminate:` while a sheet is
    /// attached (`FabricApplication`), and queues a sheet begun while another one shows, so a quit question begun behind
    /// an open Details sheet waited unseen. Every signed-in account's sheets, menus, cards and suggestions that lose
    /// nothing go (`AccountUIScope.closeForQuit(everything:)`); with `everything` (the person chose to quit over a form or
    /// a question, or the session ends) its forms and questions too, and every other sheet on the main window (Export
    /// Logs, an alert), each ended as Cancel ends it. The verification sheet is closed through its own close, which
    /// cancels its flow at the other device. Windows of their own stay (a call, View Source, Settings). Called before
    /// AppKit terminates and again before the notification question.
    func clearForQuit(everything: Bool) {
        // The verification sheet loses nothing: its own close ends it and cancels its flow at the other device, so
        // nothing waits there for a Mac that quit. It goes first, since it may stand on the first-run pages.
        verificationClose?()
        if let form, everything || form.kind.lossAtQuit == nil {
            closeForm()
        }
        for account in scopes.accounts {
            scopes.scope(of: account).closeForQuit(everything: everything)
        }
        guard everything, let window else {
            return
        }
        let holder = parts.sheets.holder(of: window)
        for sheet in holder.sheets.reversed() {
            AccountUIScope.end(sheet, on: holder)
        }
    }
}

/// Whether an account the quit dialog named left while it showed.
@MainActor
private final class QuitWithdrawal {
    /// Whether it did.
    var withdrawn = false
}

/// Waits for a quit sheet's decision through Observation. The decision is the user's (a button of the sheet), so the
/// wait is an external wait on `app.quitDecision` (backbone 3.7): a manual clock's `settle` does not wait for it, and a
/// test that decides for the user awaits the decision itself.
@MainActor
private enum QuitDecisionWait {
    /// The decision `model` reaches.
    static func decision(of model: QuitSheetModel) async -> QuitDecision {
        let activity = Activity.current
        return await ExternalWait.wait(on: "app.quitDecision") { (resumer: TrackedResumer<QuitDecision, Never>) in
            watch(model, resumer: resumer, in: activity)
        }
    }

    /// Resumes `resumer` once `model` decided, watching its state until then; each re-read after a change is a task of
    /// `activity` (the quit's, tracked on a manual clock) on a later main-actor turn.
    private static func watch(_ model: QuitSheetModel, resumer: TrackedResumer<QuitDecision, Never>, in activity: Activity) {
        let state = withObservationTracking {
            model.state
        } onChange: {
            let rewatch: @MainActor () async -> Void = { watch(model, resumer: resumer, in: activity) }
            activity.root("app.quitDecision.watch", operation: rewatch)
        }
        if case .decided(let decision) = state {
            _ = resumer.resume(returning: decision)
        }
    }
}
