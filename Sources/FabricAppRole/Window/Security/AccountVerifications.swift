internal import FabricCore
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
/// the same flow; a flow that ends while its sheet is open keeps the sheet on its result until the user closes it.
///
/// ```swift
/// let verifications = AccountVerifications(device: own, readers: readers, feed: feed, commands: commands)
/// verifications.present = { model in window.showVerification(model) }
/// verifications.start()
/// ```
package final class AccountVerifications {
    /// This device.
    private let device: OwnDevice
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// Records the user's actions.
    package let gateway: InboxVerifications
    /// The user's languages, for the names of the emoji.
    private let languages: [String]
    /// Shows a sheet; set by the window.
    package var present: (VerificationSheetModel) -> Void = { _ in }
    /// The sheet shown, if any.
    package private(set) var shown: VerificationSheetModel?
    /// The flows whose sheet the user closed.
    private var closed: Set<FlowID> = []
    /// The flows of the last read, by ID.
    package private(set) var flows: [FlowID: FlowSummary] = [:]
    /// The reads of the store taken in so far (tests and diagnostics).
    package private(set) var reads = 0
    /// The watch.
    private let tasks = ModelTasks()

    /// The flows of `device`'s account, read through `readers` at each commit of `feed`, acted on through `commands`.
    package init(device: OwnDevice, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, languages: [String] = Locale.preferredLanguages) {
        self.device = device
        self.readers = readers
        self.feed = feed
        self.languages = languages
        gateway = InboxVerifications(commands: commands)
    }

    /// Starts watching the account's flows.
    package func start() {
        let feed = feed
        let readers = readers
        let reader = VerificationFlowReader(device: device)
        tasks.spawn { [weak self] in
            let subscription = feed.subscribeToEveryCommit()
            var wakeups = subscription.wakeups.makeAsyncIterator()
            while !Task.isCancelled {
                if let read = await Self.read(reader, readers: readers) {
                    self?.apply(read)
                }
                guard await wakeups.next() != nil else {
                    return
                }
                _ = subscription.drain()
            }
        }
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
        let reader = VerificationFlowReader(device: device)
        let readers = readers
        let subscription = feed.subscribeToEveryCommit()
        switch await gateway.start(target) {
        case .failed(let failure):
            return .failed(failure)
        case .accepted:
            break
        }
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            if let read = await Self.read(reader, readers: readers),
                let new = read.first(where: { !before.contains($0.id) && $0.role == .initiator && $0.phase.isOpen })
            {
                return .started(new.id)
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .stoppedWaiting
    }

    /// Every flow the store holds now, or nil when it cannot be read.
    private static func read(_ reader: VerificationFlowReader, readers: ReaderPool) async -> [FlowSummary]? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.value
        } catch {
            Log.ui.error("the verification flows could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Takes in a read: the shown sheet follows its flow; an open flow without a sheet gets one when none is shown.
    private func apply(_ read: [FlowSummary]) {
        flows = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        reads += 1
        if let shown, let flow = flows[shown.flowID] {
            shown.update(VerificationFlowSnapshot(flow))
        }
        presentNext()
    }

    /// Shows the sheet of the newest open flow the user has not closed, when no sheet is shown.
    private func presentNext() {
        guard shown == nil,
            let flow = flows.values.filter({ $0.phase.isOpen && !closed.contains($0.id) }).max(by: { $0.expiresAt.milliseconds < $1.expiresAt.milliseconds })
        else {
            return
        }
        let model = VerificationSheetModel(flow: VerificationFlowSnapshot(flow), gateway: gateway, languages: languages, time: .system)
        shown = model
        present(model)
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
