internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import FabricUI
internal import os

/// PN's quit sheet (PN 1.10.4, ES 1.8.11): before the app quits, every account whose notifications would stop or
/// worsen once Fabric is closed (`EffectiveNotificationState.isWorseAfterQuit`) is named with its reason; the user
/// fixes the most important reason instead of quitting, or quits anyway, silencing the reasons ticked "Don't ask
/// again". Nothing is asked while the runtime does not run, or when no account has a reason the user has not silenced.
extension AppComposition {
    /// Asks whether to quit, when quitting would leave an account's notifications worse; returns how to go on.
    package func confirmQuit() async -> QuitConfirmation {
        guard case .running = phase, let process, let window, let agentStatus, let bannerActions else {
            return .quit
        }
        let reading = await process.listedAccounts()
        let accounts = reading.accounts ?? window.signedInAccounts
        let concerns = await Self.concerns(of: accounts, in: process, agent: agentStatus)
        guard
            let model = await QuitSheetModel.prepare(
                concerns: concerns, suppression: parts.preferences.quitSuppression, accountsUnreadable: reading.accounts == nil)
        else {
            return .quit
        }
        switch await window.askToQuit(model) {
        case .quit:
            return .quit
        case .fix(let button):
            bannerActions.perform(button)
            return .stay
        case .cancel:
            return .stay
        }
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
            concerns.append(QuitConcern(account: account.key, name: account.userId.rawValue, state: snapshot.effective))
        }
        return concerns
    }
}

/// How the app goes on after the quit question.
nonisolated package enum QuitConfirmation: Sendable, Equatable {
    /// Quit.
    case quit
    /// Do not quit: the user chose to fix the reason.
    case stay
}

/// The quit alert on the main window (DESIGN.md 3.30.4): a sheet on the main window, or app-modal with no window
/// shown.
extension MainWindowController {
    /// Shows `model`'s alert and returns the user's decision.
    func askToQuit(_ model: QuitSheetModel) async -> QuitDecision {
        statistics.quitSheets += 1
        quitSheet = model
        let quit = QuitAlert(model: model)
        quitAlert = quit
        switch parts.presentation {
        case .onScreen:
            if let window, window.isVisible {
                quit.alert.beginSheetModal(for: window) { response in
                    quit.answer(response)
                }
            } else {
                quit.answer(quit.alert.runModal())
            }
        case .offscreen:
            quit.alert.layout()
        }
        let decision = await QuitDecisionWait.decision(of: model)
        if let attached = window?.attachedSheet, attached === quit.alert.window {
            window?.endSheet(attached)
        }
        quitSheet = nil
        quitAlert = nil
        return decision
    }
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
