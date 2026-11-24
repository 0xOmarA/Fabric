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
    /// Records the user's actions. Settable so a test can record them through a submitter that holds them, and see what
    /// waits for a recording (a quit waits for the cancels, `cancelsRecorded()`); a sheet keeps the gateway it was made with.
    package var gateway: InboxVerifications
    /// The user's languages, for the names of the emoji.
    private let languages: [String]
    /// The account's clocks, which each sheet's response wait is timed on.
    private let time: TimeSource
    /// Shows a sheet; set by the window.
    package var present: (VerificationSheetModel) -> Void = { _ in }
    /// Shows the sheet of a flow the person just asked for here (Settings' Verify This Mac…, a profile's Verify), also
    /// while the window shows another account: set by the window, which then shows this account first, so asking always
    /// ends in the sheet in front. `present` when not set.
    package var presentAsked: ((VerificationSheetModel) -> Void)?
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
    /// The cancels of closed flows still being recorded, which a quit waits for (`cancelsRecorded()`).
    private let cancels: ModelTasks
    /// The account's own user, whose other devices this device's own requests go to.
    private let ownUser: UserId?
    /// Whether the first read after `start` was taken: requests to the own devices still open then were left by an earlier
    /// run of the app, whose sheet is gone, and are cancelled at the other side.
    private var sweptLeftovers = false

    /// The flows of `device`'s account, read through `readers` at each commit of `feed`, acted on through `commands`, the
    /// sheets' waits timed on `time`.
    package convenience init(
        device: OwnDevice, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, time: TimeSource,
        languages: [String] = Locale.preferredLanguages
    ) {
        self.init(
            source: StoreFlowSource(device: device, readers: readers), feed: feed, commands: commands, time: time, languages: languages,
            ownUser: device.user)
    }

    /// The flows `source` reads at each commit of `feed`, acted on through `commands`, the sheets' waits timed on `time`.
    package init(
        source: any VerificationFlowSource, feed: ChangeFeed, commands: any CommandSubmitter, time: TimeSource, languages: [String],
        ownUser: UserId? = nil
    ) {
        tasks = ModelTasks(census: feed.census)
        cancels = ModelTasks(census: feed.census)
        self.ownUser = ownUser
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

    /// Returns once every task the verifications started has returned (the cancels and starts they record): a test reads
    /// what they recorded once, instead of waiting for the one command it expects.
    package func settled() async {
        await tasks.settled()
        await cancels.settled()
    }

    /// Returns once every cancel of a closed flow is recorded. A quit waits for it before the accounts yield, so a flow
    /// whose sheet the quit closed is cancelled at the other device by whichever process owns the account next, even
    /// though the app ends at once.
    package func cancelsRecorded() async {
        await cancels.settled()
    }

    /// The watch's tasks still running (tests check it returns to zero once stopped).
    package var runningTasks: Int {
        tasks.count
    }

    /// The user closed the sheet of `model`: it is not shown again for its flow, a flow still open is cancelled at the
    /// other side (`m.user`), so nothing waits there for a sheet nobody sees, and the next open flow gets a sheet.
    package func closed(_ model: VerificationSheetModel) {
        closed.insert(model.flowID)
        cancelIfOpen(model.flowID)
        if shown === model {
            shown = nil
        }
        presentNext()
    }

    /// Asks `target` to verify (a profile's Verify, the security pane's verification) and returns the new flow once the
    /// store holds it, or why it could not be asked; the sheet of the new flow opens by itself.
    package func request(_ target: VerificationTarget) async -> VerificationRequestOutcome {
        // Never two requests to the own devices at once: a matrix-rust-sdk device that holds two cancels both (the owner's
        // log: every click sent one, and each pair died together). Asking again while one is open shows that one.
        if Self.asksOwnDevices(target), let open = openOwnRequest() {
            bringForward(open.id, asked: true)
            return .started(open.id)
        }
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
                    // The flow the user just asked for is the one shown, whatever sheet showed before: a sheet left
                    // from an earlier flow (one that ended, or that waits on a request nobody answers) never holds it
                    // back, so asking always ends in a sheet in front.
                    take(read, asked: open.id)
                    bringForward(open.id, asked: true)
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
        take(read, asked: nil)
    }

    /// `take(_:)`, where `asked` is the flow the user just asked for, never a leftover.
    private func take(_ read: [FlowSummary], asked: FlowID?) {
        flows = Dictionary(read.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        reads += 1
        if !sweptLeftovers {
            sweptLeftovers = true
            for flow in flows.values where isOwnRequest(flow) && flow.phase.isOpen && flow.id != asked {
                closed.insert(flow.id)
                cancelIfOpen(flow.id)
            }
        }
        if let shown, let flow = flows[shown.flowID] {
            if Self.closesQuietly(flow, interaction: shown.interaction) {
                closed.insert(flow.id)
                self.shown = nil
                dismiss(shown)
            } else {
                shown.update(VerificationFlowSnapshot(flow))
                let peer = peer(of: flow)
                if shown.state.subject?.peer != peer {
                    shown.updateSubject(VerificationSubject(peer: peer, verifyingThisMac: shown.state.subject?.verifyingThisMac ?? false))
                }
            }
        }
        if let answer = answerToShownRequest() {
            bringForward(answer.id)
        }
        presentNext(asked: asked)
    }

    /// The request the other side sent while the sheet shows this side's own request still waiting for an answer from
    /// the same person: the user answered on the other device by asking from there (Element's "verify this new login"
    /// asks the new device itself), so that request is the one to show, and this side's own is withdrawn.
    private func answerToShownRequest() -> FlowSummary? {
        guard let shown, let waiting = flows[shown.flowID], waiting.role == .initiator, case .requested = waiting.phase else {
            return nil
        }
        return flows.values.filter { flow in
            flow.role == .responder && flow.peerUser == waiting.peerUser && flow.phase.isOpen && !closed.contains(flow.id)
                && Self.isOlder(waiting, than: flow)
        }.max(by: { Self.isOlder($0, than: $1) })
    }

    /// Shows the sheet of the open flow `id` in place of the sheet shown, which closes, its flow cancelled at the other
    /// side if still open.
    private func bringForward(_ id: FlowID, asked: Bool = false) {
        guard let flow = flows[id], flow.phase.isOpen else {
            return
        }
        if let current = shown, current.flowID != id {
            closed.insert(current.flowID)
            cancelIfOpen(current.flowID)
            shown = nil
            dismiss(current)
        }
        closed.remove(id)
        if let shown {
            // The account's watch may have read the flow first and shown its sheet the way an arriving flow's is shown,
            // which waits while the window shows another account: the person asked for it, so it comes up in front.
            if asked, let presentAsked {
                presentAsked(shown)
            }
            return
        }
        let model = sheet(for: flow)
        shown = model
        if asked, let presentAsked {
            presentAsked(model)
        } else {
            present(model)
        }
    }

    /// The sheet of `flow`; one of this device's requests to its own devices can be asked again from its end.
    private func sheet(for flow: FlowSummary) -> VerificationSheetModel {
        var restart: (@MainActor @Sendable () -> Void)?
        if isOwnRequest(flow) {
            restart = { @MainActor @Sendable [weak self] in
                guard let self else {
                    return
                }
                self.tasks.spawn { [weak self] in
                    _ = await self?.request(.ownDevices)
                }
            }
        }
        return VerificationSheetModel(
            flow: VerificationFlowSnapshot(flow), gateway: gateway, languages: languages, time: time,
            subject: VerificationSubject(peer: peer(of: flow)), restart: restart)
    }

    /// An own-account flow identifies a device; a flow with another account identifies its full user ID.
    private func peer(of flow: FlowSummary) -> VerificationPeer {
        flow.peerUser == ownUser ? .ownDevice(flow.peerDevice) : .person(flow.peerUser)
    }

    /// Whether `flow` is a request this device sent to its own other devices.
    private func isOwnRequest(_ flow: FlowSummary) -> Bool {
        flow.role == .initiator && flow.peerUser == ownUser && flow.transport == .toDevice
    }

    /// This device's open request to its own devices, if one is open.
    private func openOwnRequest() -> FlowSummary? {
        flows.values.filter { isOwnRequest($0) && $0.phase.isOpen }.max(by: { Self.isOlder($0, than: $1) })
    }

    /// Whether `target` asks this account's own devices.
    private static func asksOwnDevices(_ target: VerificationTarget) -> Bool {
        switch target {
        case .ownDevices, .ownDevice: true
        case .user, .userInChat, .legacyDevice: false
        }
    }

    /// Withdraws the flow `id` the user turned away from before its sheet mattered (Skip on first run while its request
    /// was being sent): cancelled at the other side when open, its sheet taken away, never shown again.
    package func withdraw(_ id: FlowID) {
        closed.insert(id)
        cancelIfOpen(id)
        if let current = shown, current.flowID == id {
            shown = nil
            dismiss(current)
        }
        presentNext()
    }

    /// Cancels `id` at the other side (`m.user`) when the last read has it open.
    private func cancelIfOpen(_ id: FlowID) {
        guard flows[id]?.phase.isOpen == true else {
            return
        }
        let gateway = gateway
        cancels.spawn {
            if case .failed(let failure) = await gateway.submit(.cancel, to: id) {
                Log.ui.error("a verification nobody sees could not be cancelled: \(cases: failure)")
            }
        }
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
    private func presentNext(asked: FlowID? = nil) {
        guard shown == nil,
            let flow = flows.values.filter({ $0.phase.isOpen && !closed.contains($0.id) }).max(by: { Self.isOlder($0, than: $1) })
        else {
            return
        }
        let model = sheet(for: flow)
        shown = model
        if flow.id == asked, let presentAsked {
            presentAsked(model)
        } else {
            present(model)
        }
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
            Log.ui.error("the verification flows could not be read: \(cases: error)")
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
            Log.ui.error("a verification action could not be recorded: \(cases: error)")
            return .failed(.storage(StoreUnavailability(error)))
        }
    }
}
