package import FabricPresentation
package import FabricAccount
package import FabricCore

/// Where the security pane's one running action stands.
nonisolated package enum SecurityActionState: Sendable, Equatable {
    /// Nothing runs.
    case idle
    /// A destructive action waits for the user to confirm, with what it loses named.
    case confirming(SecurityAction)
    /// An action runs; it ends in `finished` at the latest when its deadline passes.
    case running(SecurityAction)
    /// The action ended, with its typed result, until the user dismisses it.
    case finished(SecurityAction, SecurityResult)

    /// The action the finished one offers next: a backup reset that ended because the old backup holds keys this Mac
    /// could not restore offers the same reset accepting the loss of exactly the count the server named, which asks for
    /// confirmation again (EI 1.27, C73). Nil otherwise.
    package var followUp: SecurityAction? {
        guard case .finished(let action, .consentRequired(let count)) = self else {
            return nil
        }
        switch action {
        case .resetBackup(let entry), .resetBackupLosingKeys(let entry, _): return .resetBackupLosingKeys(entry, keysAtRisk: count)
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .bootstrapCrossSigning, .resetIdentity, .enableBackup, .disableBackup, .exportKeys,
            .importKeys, .startVerification, .withdrawVerification, .acknowledgeIdentityChange, .storeHeldSecrets, .reencryptUnderDefault,
            .removeOtherCopies, .showKeptRecoveryKey, .confirmRecoveryKeySaved:
            return nil
        }
    }
}

/// The model behind every button of the security pane (ES 1.8.11, EI E7): runs one action at a time to a typed
/// terminal state.
///
/// * An action that loses something first shows its consequences (`confirming`) and runs only after `confirm()`;
///   declining changes nothing. Resetting the backup constructs the `DestructiveConsent` at that confirmation and
///   nowhere else (this file is on `scripts/consent-allowlist.txt`).
/// * A running action has a deadline (`SecurityAction.deadline`) that does not count the time the user spends on an
///   authentication prompt; when it passes, the model cancels the wait and finishes with `timedOut`, and an answer that
///   arrives later is discarded, so the state never changes again behind the user's back.
/// * Whatever the gateway reports, the model ends in `finished`: a spinner without an end is not representable.
///
/// ```swift
/// let model = SecurityActionModel(account: key, gateway: gateway, stages: stages)
/// model.begin(.resetBackup(entry))   // .confirming
/// model.confirm()                    // .running, then .finished(.resetBackup(entry), result)
/// ```
package final class SecurityActionModel: StateModel<SecurityActionState> {
    /// The account the actions change.
    private let account: AccountKey
    /// Runs the actions.
    private let gateway: any SecurityOperating
    /// The sheet that answers authentication prompts.
    package let stages: UIAStageModel
    /// Measures the deadlines.
    private let clock: OpenedClock
    /// The activity the deadline tasks are counted in.
    private let activity: Activity
    /// What the account may do: an action it is not offered ends refused before anything runs (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Owns the running action.
    private let tasks: ModelTasks
    /// Owns the deadline of the running action.
    private let deadlines: ModelTasks
    /// The number of the action that may still change the state.
    private var attempt = 0
    /// Puts a recovery key on the pasteboard as a secret: marked, and taken off after its time (the window's
    /// `SecretCopies`); nothing until the window that shows the key sets it.
    package var copySecret: (String) -> Void = { _ in }
    /// Saves a recovery key to a file the person chooses and hears how it ended (C-235); cancelled until the window that
    /// shows the key sets it.
    package var saveSecret: (String, @escaping @MainActor (RecoveryKeySave) -> Void) -> Void = { _, ended in ended(.cancelled) }
    /// How many results were thrown away because their action ended already (tests and diagnostics): the late answer
    /// of an action that timed out.
    package private(set) var discardedResults = 0

    /// A model running actions of `account` through `gateway`, with `stages` for authentication prompts, its tasks counted
    /// in `census` (the account's composition's when the composition builds it, so a running action counts in its
    /// activity however the pane was first asked for).
    package init(
        account: AccountKey, gateway: any SecurityOperating, stages: UIAStageModel, capabilities: LiveCapabilities = LiveCapabilities(.member),
        time: TimeSource, census: ResourceCensus = .standalone()
    ) {
        tasks = ModelTasks(census: census)
        deadlines = ModelTasks(census: census)
        self.account = account
        self.capabilities = capabilities
        self.gateway = gateway
        self.stages = stages
        clock = .continuous(of: time)
        activity = time.activity
        super.init(.idle)
        settles(on: tasks)
    }

    /// The number of tasks still running (tests and diagnostics): the action's and its deadline's.
    package var runningTasks: Int {
        tasks.count + deadlines.count
    }

    /// Starts `action`, or asks for confirmation first when it loses something. Ignored while another action runs or
    /// waits for confirmation, and while a recovery key is shown, so no other press replaces it before the person wrote it
    /// down; the key's own actions still run then (Show Recovery Key… and I Saved It, `SecurityAction.actsOnTheShownKey`):
    /// a key that arrived after first run closed, which nobody saw, must still be shown from its reminder.
    package func begin(_ action: SecurityAction) {
        guard !isBusy || (!isRunningOrAsking && action.actsOnTheShownKey) else {
            return
        }
        guard case .offered = availability(of: action) else {
            move(to: .finished(action, .refused(.needsFullAccount(action.accountAction))))
            return
        }
        if action.needsConfirmation {
            move(to: .confirming(action))
        } else {
            run(action, consent: nil)
        }
    }

    /// Whether an action runs or waits for its confirmation.
    private var isRunningOrAsking: Bool {
        switch state {
        case .confirming, .running: true
        case .idle, .finished: false
        }
    }

    /// Whether an action runs or waits for its confirmation, or a recovery key made for the user is shown: `begin`
    /// ignores every action meanwhile, so the pane's controls and the input sheets' Continue wait too, rather than take
    /// input that would be dropped or, the next action's state replacing the finished one, wipe the key before the user
    /// wrote it down.
    package var isBusy: Bool {
        switch state {
        case .idle: false
        case .finished(_, let result): result.showsRecoveryKey
        case .confirming, .running: true
        }
    }

    /// Whether `action` is offered: a button whose action is not is drawn disabled with the reason as help text.
    package func availability(of action: SecurityAction) -> ActionAvailability {
        capabilities.availability(of: action.accountAction)
    }

    /// The user confirmed the action named by the confirmation.
    package func confirm() {
        guard case .confirming(let action) = state else {
            return
        }
        switch action {
        case .resetBackup, .resetBackupLosingKeys: run(action, consent: DestructiveConsent(confirming: .keyBackup(account)))
        case .removeOtherCopies: run(action, consent: DestructiveConsent(confirming: .secretStorageCopies(account)))
        case .setUpRecovery, .changeRecoveryKey, .enterRecovery, .bootstrapCrossSigning, .resetIdentity, .enableBackup, .disableBackup, .exportKeys,
            .importKeys, .startVerification, .withdrawVerification, .acknowledgeIdentityChange, .storeHeldSecrets, .reencryptUnderDefault,
            .showKeptRecoveryKey, .confirmRecoveryKeySaved:
            run(action, consent: nil)
        }
    }

    /// The user declined the confirmation: nothing runs and nothing changes.
    package func decline() {
        guard case .confirming = state else {
            return
        }
        move(to: .idle)
    }

    /// The user saw how the action ended.
    package func dismiss() {
        guard case .finished = state else {
            return
        }
        move(to: .idle)
    }

    /// Runs `action` with its deadline.
    private func run(_ action: SecurityAction, consent: DestructiveConsent?) {
        attempt += 1
        let mine = attempt
        move(to: .running(action))
        startDeadline(of: action, attempt: mine)
        let gateway = gateway
        let responder = PausingResponder(model: self, action: action, attempt: mine, stages: stages)
        tasks.spawn { [weak self] in
            let result = await gateway.perform(action, consent: consent, responder: responder)
            self?.finish(action, with: result, attempt: mine)
        }
    }

    /// Ends the action with `result` when it is still the current one: while it runs, or, for an action whose result comes
    /// after its deadline (`showsLateResult`), while the pane still says it timed out or shows nothing newer. The sheet
    /// checking its answer closes.
    private func finish(_ action: SecurityAction, with result: SecurityResult, attempt mine: Int) {
        stages.ended(.securityAction)
        guard mine == attempt, Self.takesResult(of: action, in: state) else {
            discardedResults += 1
            return
        }
        deadlines.cancelAll()
        move(to: .finished(action, result.normalised))
    }

    /// Whether `state` takes the result of `action`'s current attempt.
    private static func takesResult(of action: SecurityAction, in state: SecurityActionState) -> Bool {
        switch state {
        case .running: true
        case .finished(action, .timedOut), .idle: action.showsLateResult
        case .finished, .confirming: false
        }
    }

    /// Starts counting `action`'s deadline.
    fileprivate func startDeadline(of action: SecurityAction, attempt mine: Int) {
        deadlines.cancelAll()
        guard mine == attempt, case .running = state else {
            return
        }
        let limit = action.deadline
        let clock = clock
        deadlines.spawn(tracked: activity, "form.securityActionDeadline") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: limit)
            } catch {
                return
            }
            self?.expire(action, attempt: mine)
        }
    }

    /// Stops counting while the user answers a prompt.
    fileprivate func pauseDeadline(attempt mine: Int) {
        if mine == attempt {
            deadlines.cancelAll()
        }
    }

    /// Ends a running action whose deadline passed. An action whose result comes after it (`showsLateResult`) keeps its
    /// attempt, so that result still ends it; every other one is stopped.
    private func expire(_ action: SecurityAction, attempt mine: Int) {
        guard mine == attempt, case .running = state else {
            return
        }
        if !action.showsLateResult {
            attempt += 1
            tasks.cancelAll()
        }
        stages.cancel()
        move(to: .finished(action, .timedOut))
    }
}

/// The responder the gateway asks: the stage sheet, with the action's deadline paused while the user answers.
@MainActor
private final class PausingResponder: UIAResponder {
    /// The model whose deadline pauses; weak so a closed pane frees it.
    private weak let model: SecurityActionModel?
    /// The action the prompt belongs to.
    private let action: SecurityAction
    /// The action's attempt number.
    private let attempt: Int
    /// The sheet that shows the prompt.
    private let stages: UIAStageModel

    /// A responder for the action's attempt.
    init(model: SecurityActionModel, action: SecurityAction, attempt: Int, stages: UIAStageModel) {
        self.model = model
        self.action = action
        self.attempt = attempt
        self.stages = stages
    }

    /// Shows the prompt and returns the user's answer, with the deadline paused meanwhile and restarted after.
    nonisolated func respond(to request: UIAStageRequest) async -> UIAAnswer {
        await ask(request)
    }

    /// Pauses, asks, restarts.
    @MainActor
    private func ask(_ request: UIAStageRequest) async -> UIAAnswer {
        model?.pauseDeadline(attempt: attempt)
        let answer = await stages.responder(for: .securityAction).respond(to: request)
        model?.startDeadline(of: action, attempt: attempt)
        return answer
    }
}
