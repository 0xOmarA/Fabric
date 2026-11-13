package import FabricCore
package import FabricE2EE
internal import FabricPresentation
package import FabricStore
package import FabricUI
package import FabricWork
internal import Foundation
internal import os

/// The verification flows of one account as the window shows them (ES 1.8.11, EI 1.24): each open flow gets FabricUI's
/// verification sheet, whichever side started it, one sheet at a time, and every later phase of the flow reaches that
/// sheet's model.
///
/// Flows are read with EI's `VerificationFlowReader` from the account's UI reader pool at every commit of its feed, so a
/// request that arrives while the agent owns the account appears as soon as the relay carries the commit. The user's
/// actions are `e2ee.verification` commands recorded in the account's inbox from this process (`InboxVerifications`);
/// the owner's import moves the flow, and the sheet sees the new phase. A sheet the user closed is not shown again for
/// the same flow; a flow that ends while its sheet is open keeps the sheet on its result until the user closes it, with
/// one exception: an incoming request the user has not touched that ends by the requester's cancel, an answer on
/// another own device (`m.accepted`, or in a room that device's ready) or its prompt deadline closes quietly and leaves
/// the queue, as the spec has the prompt "hidden if an appropriate `m.key.verification.cancel` message is received"
/// (EI 1.24, R033).
///
/// ```swift
/// let verifications = AccountVerifications(device: own, readers: readers, feed: feed, commands: commands, time: time)
/// verifications.present = { model in window.showVerification(model) }
/// verifications.dismiss = { model in window.closeVerification(model) }
/// verifications.start()
/// ```
package final class AccountVerifications {
    /// Reads the account's flows.
    private let source: any VerificationFlowSource
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// Records the user's actions.
    package let gateway: InboxVerifications
    /// The user's languages, for the names of the emoji.
    private let languages: [String]
    /// The account's clocks, which each sheet's response wait is timed on.
    private let time: TimeSource
    /// Shows a sheet; set by the window.
    package var present: (VerificationSheetModel) -> Void = { _ in }
    /// Takes a sheet away that closed by itself (an untouched incoming request that ended elsewhere); set by the window.
    package var dismiss: (VerificationSheetModel) -> Void = { _ in }
    /// The sheet shown, if any.
    package private(set) var shown: VerificationSheetModel?
    /// The flows whose sheet the user closed.
    private var closed: Set<FlowID> = []
    /// The flows of the last read, by ID.
    package private(set) var flows: [FlowID: FlowSummary] = [:]
    /// The reads of the store taken in so far (tests and diagnostics).
    package private(set) var reads = 0
    /// The watch.
    private let tasks: ModelTasks

    /// The flows of `device`'s account, read through `readers` at each commit of `feed`, acted on through `commands`, the
    /// sheets' waits timed on `time`.
    package convenience init(
        device: OwnDevice, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, time: TimeSource,
        languages: [String] = Locale.preferredLanguages
    ) {
        self.init(source: StoreFlowSource(device: device, readers: readers), feed: feed, commands: commands, time: time, languages: languages)
    }

    /// The flows `source` reads at each commit of `feed`, acted on through `commands`, the sheets' waits timed on `time`.
    package init(source: any VerificationFlowSource, feed: ChangeFeed, commands: any CommandSubmitter, time: TimeSource, languages: [String]) {
        tasks = ModelTasks(census: feed.census)
        self.source = source
        self.feed = feed
        self.time = time
        self.languages = languages
        gateway = InboxVerifications(commands: commands)
    }

    /// Starts watching the account's flows.
    package func start() {
        let feed = feed
        let source = source
        tasks.spawn { [weak self] in
            let subscription = feed.subscribeToEveryCommit()
            var wakeups = subscription.wakeups.makeAsyncIterator()
            while !Task.isCancelled {
                if let read = await source.flows() {
                    self?.take(read)
                }
                guard await wakeups.next() != nil else {
                    return
                }
                _ = subscription.drain()
            }
        }
    }

    /// Stops watching the account's flows: the account left, so no sheet of it is read or presented again.
    package func stop() {
        tasks.cancelAll()
    }

    /// The watch's tasks still running (tests check it returns to zero once stopped).
    package var runningTasks: Int {
        tasks.count
    }

    /// The user closed the sheet of `model`: it is not shown again for its flow, and the next open flow gets a sheet.
    package func closed(_ model: VerificationSheetModel) {
        closed.insert(model.flowID)
        if shown === model {
            shown = nil
        }
        presentNext()
    }

    /// Asks `target` to verify (a profile's Verify, the security pane's verification) and returns the new flow once the
    /// store holds it, or why it could not be asked; the sheet of the new flow opens by itself.
    package func request(_ target: VerificationTarget) async -> VerificationRequestOutcome {
        let before = Set(flows.keys)
        let source = source
        let subscription = feed.subscribeToEveryCommit()
        switch await gateway.start(target) {
        case .failed(let failure):
            return .failed(failure)
        case .accepted:
            break
        }
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            if let read = await source.flows() {
                let new = read.filter { !before.contains($0.id) && $0.role == .initiator }
                if let open = new.first(where: { $0.phase.isOpen }) {
                    return .started(open.id)
                }
                // A start the service could not begin is recorded as a flow that already failed, with its reason
                // (`VerificationCommandHandler`): say it now rather than wait for a flow that never opens.
                if let refused = new.lazy.compactMap({ flow -> VerificationFailure? in
                    if case .done(.failed(let failure)) = flow.phase { failure } else { nil }
                }).first {
                    return .refused(refused)
                }
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .stoppedWaiting
    }

    /// Takes in a read of every flow (the watch's step at each commit): the shown sheet follows its flow, or closes
    /// quietly when `closesQuietly` says so; an open flow without a sheet gets one when none is shown.
    package func take(_ read: [FlowSummary]) {
        flows = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        reads += 1
        if let shown, let flow = flows[shown.flowID] {
            if Self.closesQuietly(flow, interaction: shown.interaction) {
                closed.insert(flow.id)
                self.shown = nil
                dismiss(shown)
            } else {
                shown.update(VerificationFlowSnapshot(flow))
            }
        }
        presentNext()
    }

    /// Whether the sheet of `flow` closes by itself: an incoming request the user has not touched that ended without
    /// them, by the requester's cancel, an answer or decline on another own device, or its prompt deadline (spec "Key
    /// verification framework": the prompt is dismissed at its deadline and "hidden if an appropriate
    /// `m.key.verification.cancel` message is received"). A sheet the user acted on keeps its result.
    package static func closesQuietly(_ flow: FlowSummary, interaction: SheetInteraction) -> Bool {
        guard flow.role == .responder, case .untouched = interaction else {
            return false
        }
        switch flow.phase {
        case .done(.cancelled(by: .peer, _)), .done(.timedOut): return true
        case .done, .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld, .confirmingSignatures,
            .awaitingSecrets:
            return false
        }
    }

    /// Shows the sheet of the newest open flow the user has not closed, when no sheet is shown: the one most recently
    /// begun (a received request's receipt), so of two open requests the newest is the one offered.
    private func presentNext() {
        guard shown == nil,
            let flow = flows.values.filter({ $0.phase.isOpen && !closed.contains($0.id) }).max(by: { Self.isOlder($0, than: $1) })
        else {
            return
        }
        let model = VerificationSheetModel(flow: VerificationFlowSnapshot(flow), gateway: gateway, languages: languages, time: time)
        shown = model
        present(model)
    }

    /// Whether `flow` began before `other` (ties broken by the later deadline, then the flow ID, so the choice never
    /// depends on dictionary order).
    private static func isOlder(_ flow: FlowSummary, than other: FlowSummary) -> Bool {
        if flow.startedAt != other.startedAt {
            return flow.startedAt < other.startedAt
        }
        if flow.expiresAt != other.expiresAt {
            return flow.expiresAt < other.expiresAt
        }
        return flow.id.rawValue < other.id.rawValue
    }
}

/// Where the account's verification flows come from: the store through EI's reader in production, a script in tests.
package protocol VerificationFlowSource: Sendable {
    /// Every flow the store holds now, or nil when it cannot be read.
    func flows() async -> [FlowSummary]?
}

/// The flows of one account read from its store with EI's `VerificationFlowReader` (EI 5.1).
struct StoreFlowSource: VerificationFlowSource {
    /// This device.
    let device: OwnDevice
    /// The account's UI reader pool.
    let readers: ReaderPool

    /// Every flow the store holds now, or nil when it cannot be read.
    func flows() async -> [FlowSummary]? {
        let reader = VerificationFlowReader(device: device)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.value
        } catch {
            Log.ui.error("the verification flows could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// How asking for a verification ended.
nonisolated package enum VerificationRequestOutcome: Sendable, Equatable {
    /// The store holds the new flow.
    case started(FlowID)
    /// The request could not be recorded.
    case failed(VerificationSubmissionFailure)
    /// The request is recorded, but nobody waits for its flow any more.
    case stoppedWaiting
    /// The service refused the start, for this reason (no device can verify this one, the device is unknown, …).
    case refused(VerificationFailure)
}

/// The verification actions of one account as `e2ee.verification` commands in its inbox (EI 1.34): recorded from any
/// process, applied by the owner's import together with the flow's effects.
nonisolated package struct InboxVerifications: VerificationActing {
    /// The account's commands.
    private let commands: any CommandSubmitter

    /// Actions submitted through `commands`.
    package init(commands: any CommandSubmitter) {
        self.commands = commands
    }

    /// Records `action` for `flow`.
    package func submit(_ action: VerificationAction, to flow: FlowID) async -> VerificationSubmission {
        await record(.act(flow, action))
    }

    /// Records a new request to `target`.
    package func start(_ target: VerificationTarget) async -> VerificationSubmission {
        await record(.start(target))
    }

    /// Records `payload` on the independent lane.
    private func record(_ payload: VerificationCommand) async -> VerificationSubmission {
        let command: Command
        do {
            command = try Command(payload, lane: .independent, origin: .ui)
        } catch {
            return .failed(.internalFault)
        }
        do {
            _ = try await commands.submit(command)
            return .accepted
        } catch {
            Log.ui.error("a verification action could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage(StoreUnavailability(error)))
        }
    }
}
