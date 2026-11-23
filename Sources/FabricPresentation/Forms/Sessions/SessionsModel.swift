package import FabricAccount
internal import FabricAPI
package import FabricCore
package import Foundation
internal import Synchronization

/// One session (device) of the account as the sessions pane shows it.
nonisolated package struct DeviceSession: Sendable, Equatable {
    /// The device.
    package let id: DeviceId
    /// The name the user or the client gave it, when it has one.
    package let name: UserText?
    /// When it was last seen, when the server says.
    package let lastSeen: Date?
    /// Whether this is the device the app runs as.
    package let isCurrent: Bool
    /// Whether it is an old session of this Mac offered for removal (EI 1.12 `retiredSessionsOffered`, ES 1.8.11).
    package let origin: SessionOrigin
    /// Whether the account cross-signed it under an identity this Mac trusts (`DeviceTrust.verified`): its row shows the
    /// seal (3.14.13).
    package let isVerified: Bool

    /// A session of its parts.
    package init(id: DeviceId, name: UserText?, lastSeen: Date?, isCurrent: Bool, origin: SessionOrigin = .listed, isVerified: Bool = false) {
        self.id = id
        self.name = name
        self.lastSeen = lastSeen
        self.isCurrent = isCurrent
        self.origin = origin
        self.isVerified = isVerified
    }

    /// This session, verified or not as `verified` says.
    package func verified(_ verified: Bool) -> DeviceSession {
        DeviceSession(id: id, name: name, lastSeen: lastSeen, isCurrent: isCurrent, origin: origin, isVerified: verified)
    }
}

/// Where a session in the list comes from.
nonisolated package enum SessionOrigin: Sendable, Equatable {
    /// The server lists it, and it is no old session of this Mac.
    case listed
    /// The device of one of the user's retired stores on this Mac, offered for removal once (Remove and Not Now) while
    /// the offer waits for the user; `serverListsIt` says whether `GET /devices` still lists it (a revoked device usually
    /// is gone already).
    case oldSessionOfThisMac(serverListsIt: Bool)
}

/// The answer to a request for the sessions.
nonisolated package enum DeviceListing: Sendable, Equatable {
    /// The sessions.
    case listed([DeviceSession])
    /// The request failed.
    case failed(ConnectionNotice)
}

/// How renaming or signing out sessions ended.
nonisolated package enum DeviceManagementOutcome: Sendable, Equatable {
    /// It worked.
    case done
    /// The user cancelled the authentication prompt; nothing changed.
    case cancelledByUser
    /// It failed.
    case failed(ConnectionNotice)
    /// The account's server does not let Fabric sign these devices out (an OAuth server, or one whose kind is not known
    /// yet): nothing was sent, and the route says where the user goes instead.
    case notOffered(DeviceSignOutRoute)
    /// The server accepted the sign-out but its device list still names a device it signed out: the sign-out is sent
    /// once per run, never again, so a server whose list lags is told about instead of asked over and over.
    case stillListed
    /// Fabric stopped following the sign-out while its request may have reached the server: it may still go through.
    case unanswered
}

/// One device as the server answers `GET /devices/{deviceId}` after a rename (CR-W5-7's read-back).
nonisolated package enum DeviceReading: Sendable, Equatable {
    /// The server's name and last activity of the device.
    case read(name: UserText?, lastSeen: Date?)
    /// The read failed: the list keeps the value it shows.
    case unread
}

/// Lists, renames and signs out sessions: the app role runs the account operations (EI 1.34), answering the
/// authentication prompt of a sign-out through `responder`.
nonisolated package protocol DeviceManaging: Sendable {
    /// The account's sessions.
    func list() async -> DeviceListing
    /// What the account's server lets the pane do (owner decision 15): whether another device is signed out natively,
    /// on the OAuth account page, or not at all; unknown while the server's facts cannot be read.
    func policy() async -> AccountManagementPolicy
    /// Gives `device` a new name.
    func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome
    /// Reads `device` back from the server (`GET /devices/{deviceId}`).
    func readBack(_ device: DeviceId) async -> DeviceReading
    /// Signs `devices` out, with the user's authentication.
    func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome
    /// Signs `devices` out as the operation `ticket` names, so `stopSignOut(_:)` can give it up while it runs.
    func signOut(_ devices: [DeviceId], ticket: OperationTicket, responder: any UIAResponder) async -> DeviceManagementOutcome
    /// Gives up the sign-out `ticket` names when nothing it sent can have taken effect (waiting at its password prompt,
    /// or behind another account operation); one whose request may be on its way is left as it is (`tooLate`).
    func stopSignOut(_ ticket: OperationTicket) async -> OperationWithdrawal
    /// Records the user's answer to the offer of the old sessions of this Mac (`edge.deviceManagement`'s
    /// `answerOldSessions`), so it is not repeated.
    func answerOldSessions(_ answer: OldSessionsAnswer) async -> DeviceManagementOutcome
}

extension DeviceManaging {
    /// `signOut(_:responder:)`, for a manager that cannot give a running sign-out up.
    package func signOut(_ devices: [DeviceId], ticket: OperationTicket, responder: any UIAResponder) async -> DeviceManagementOutcome {
        await signOut(devices, responder: responder)
    }

    /// Nothing to give up.
    package func stopSignOut(_ ticket: OperationTicket) async -> OperationWithdrawal {
        .noIntent
    }
}

/// What the sessions pane shows of the list.
nonisolated package enum SessionsListing: Sendable, Equatable {
    /// The first request is on its way.
    case loading
    /// The sessions.
    case listed([DeviceSession])
    /// The request failed; a retry button shows.
    case failed(ConnectionNotice)
}

/// What the sessions pane is doing.
nonisolated package enum SessionsActivity: Sendable, Equatable {
    /// Nothing runs.
    case idle
    /// A new name is being saved.
    case renaming(DeviceId)
    /// The user is asked to confirm signing these sessions out.
    case confirmingSignOut([DeviceId])
    /// These sessions are being signed out.
    case signingOut([DeviceId])
    /// The user declined the old-sessions offer (Not Now) and the answer is being recorded.
    case decliningOldSessions
}

/// How the last action ended.
nonisolated package enum SessionsNotice: Sendable, Equatable {
    /// The session was renamed.
    case renamed
    /// The server took the new name, but reading it back failed: the list is read again once, and the write is not
    /// repeated (C-331).
    case renamedNotReadBack
    /// The sessions were signed out.
    case signedOut(count: Int)
    /// The old sessions of this Mac are kept and not offered again.
    case oldSessionsKept
    /// The action failed.
    case failed(ConnectionNotice)
    /// The user cancelled the authentication prompt.
    case cancelled
    /// No answer in time; the action may still complete.
    case timedOut
    /// The account is not offered this (a guest signing out its other sessions, ES 1.4.7); nothing was asked.
    case needsFullAccount(AccountAction)
    /// The account's server does not let Fabric sign the session out (DESIGN 3.24.3): nothing was asked or sent, and the
    /// route says where the user goes instead (the account page's link, a line, or nothing until the server is known).
    case signOutNotOffered(DeviceSignOutRoute)
    /// The server accepted the sign-out but still lists the session; it was not asked again.
    case stillListed
    /// The sign-out has run past its limit and goes on; the person may stop it.
    case signOutStillWaiting
    /// The person pressed Stop Sign-Out; Fabric is giving it up.
    case signOutStopping
    /// The person stopped a sign-out before anything reached the server: it was given up, and nothing changed.
    case signOutStopped
    /// The person stopped a sign-out whose request may already have reached the server: it may still go through.
    case signOutUnanswered
}

/// What the sessions pane shows.
nonisolated package struct SessionsState: Sendable, Equatable {
    /// The list.
    package let listing: SessionsListing
    /// What runs.
    package let activity: SessionsActivity
    /// How the last action ended.
    package let notice: SessionsNotice?
    /// What the account's server lets the pane do, as read with the last list (`unknown` until then).
    package let management: AccountManagementPolicy
}

/// The model of Settings → Accounts → Sessions (ES 1.8.11, 1.4.5): the account's sessions with rename and sign-out.
///
/// Signing out other sessions asks for confirmation naming how many, and runs through the account operation with the
/// authentication sheet; the current session is never offered for sign-out here (that is the account's logout, a flow
/// of its own). Each list also reads what the account's server allows (`AccountManagementPolicy`, owner decision 15):
/// on an OAuth server the list and rename stay, and signing another device out is the account page's deep link of
/// `signOutRoute(for:)` (DESIGN 3.24.3, `device_management.yaml`'s MUST NOT), never a request; while the server's kind is
/// not known, nothing is signed out. After a rename the device is read back from the server and its row shows the
/// server's answer (CR-W5-7); a failed read-back keeps the row as it was.
///
/// The old sessions of this Mac (`SessionOrigin.oldSessionOfThisMac`) are offered once (EI 1.12
/// `retiredSessionsOffered`): a sign-out of an old session after which the server lists none of them any more answers the
/// offer `removed` (one it no longer lists is removed already, EI 1.12 T9, so the user may remove them one by one), and
/// Not Now (`declineOldSessions`) answers it `declined`, both through `DeviceManaging.answerOldSessions`. Once this pane answered,
/// its lists show no old session any more, even before the owner imported the answer: one the server still lists is an
/// ordinary session, one it no longer lists is left out.
///
/// ```swift
/// model.load()
/// model.rename(device, to: "Work Mac")
/// ```
package final class SessionsModel: StateModel<SessionsState> {
    /// How long a request may take before the pane says so.
    package static let limit = Duration.seconds(60)

    /// Runs the operations.
    private let manager: any DeviceManaging
    /// The sheet that answers the sign-out's authentication prompt.
    package let stages: UIAStageModel
    /// Bounds the list request.
    private let loads: AttemptRunner<SessionsLoad>
    /// Bounds sign-outs and the old-sessions answer.
    private let actions: AttemptRunner<DeviceManagementOutcome>
    /// Bounds renames with their read-back.
    private let renames: AttemptRunner<DeviceRename>
    /// Whether this pane answered the old-sessions offer.
    private var offer = OldSessionsOfferStanding.open
    /// Whether the person stopped the running sign-out.
    private var stoppedSignOut = false
    /// The running sign-out's ticket, prompt and stop, while one runs.
    private var runningSignOut: RunningSignOut?
    /// How many times an action (a rename, a sign-out, an answer to the old-sessions offer) began, so a quiet re-read
    /// that was asked before one began never shows its older list over what the action showed.
    private var actionsBegun = 0
    /// Gives a sign-out up (Stop Sign-Out).
    private let stops: AttemptRunner<OperationWithdrawal>
    /// What the account may do: a guest renames this Mac but signs out no other session (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// The Mac's clock.
    private let mac: MacClock
    /// The device whose rename sheet is open. Settings clears this when the account leaves.
    package let renameSheetDevice = ObservedValue<DeviceId?>(nil)
    /// The selected Devices row shared by the pane and its configured commands.
    package let chosenDevice = ObservedValue<DeviceId?>(nil)

    /// A pane over `manager`, with `stages` for authentication prompts, for an account of `capabilities` (a full
    /// account's unless said otherwise), its work counted in `census` (the account's composition's when the composition
    /// builds it, so the work counts in its activity however the pane was first asked for).
    package init(
        manager: any DeviceManaging, stages: UIAStageModel, capabilities: LiveCapabilities = LiveCapabilities(.member),
        time: TimeSource, census: ResourceCensus = .standalone()
    ) {
        self.manager = manager
        self.capabilities = capabilities
        self.stages = stages
        mac = time.mac
        loads = AttemptRunner(time: time, census: census)
        actions = AttemptRunner(time: time, census: census)
        renames = AttemptRunner(time: time, census: census)
        stops = AttemptRunner(time: time, census: census)
        super.init(SessionsState(listing: .loading, activity: .idle, notice: nil, management: .unknown))
        settles(on: loads)
        settles(on: actions)
        settles(on: renames)
        settles(on: stops)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        loads.runningTasks + actions.runningTasks + renames.runningTasks + stops.runningTasks
    }

    /// The Mac's time now, which the rows' "Last seen" lines count from.
    package var now: Date {
        Date(timeIntervalSince1970: TimeInterval(mac.now().milliseconds) / 1_000)
    }

    /// Requests the list, and what the server allows.
    package func load() {
        show(listing: .loading, activity: state.activity, notice: state.notice)
        let manager = manager
        loads.start(limit: Self.limit, operation: { SessionsLoad(listing: await manager.list(), management: await manager.policy()) }) { [weak self] end in
            guard let self else {
                return
            }
            let listing: SessionsListing
            var management = state.management
            switch end {
            case .finished(let load):
                management = load.management
                switch load.listing {
                case .listed(let sessions): listing = .listed(offer.shown(sessions))
                case .failed(let notice): listing = .failed(notice)
                }
            case .timedOut:
                listing = .failed(.noAnswer)
            }
            move(to: SessionsState(listing: listing, activity: state.activity, notice: state.notice, management: management))
        }
    }

    /// Reads the list again and keeps what is shown until the answer comes (DESIGN 3.24.3: the list reads `/devices`
    /// again when the window becomes active, C-330): the pane asks for it when it appears and when Fabric becomes active
    /// again, so a device signed out on the account page in the browser goes from the list on return, with no loading
    /// skeleton in between. A list still loading is left to finish; a failed one is read as `load` reads it. While an
    /// action runs nothing is read, and an answer that comes after an action began is dropped, as is a failed one: the
    /// rows shown stay until a list replaces them.
    package func refresh() {
        switch state.listing {
        case .loading:
            return
        case .failed:
            load()
            return
        case .listed:
            break
        }
        guard state.activity == .idle else {
            return
        }
        let begun = actionsBegun
        let manager = manager
        loads.start(limit: Self.limit, operation: { SessionsLoad(listing: await manager.list(), management: await manager.policy()) }) { [weak self] end in
            guard let self, actionsBegun == begun, state.activity == .idle, case .finished(let load) = end,
                case .listed(let sessions) = load.listing
            else {
                return
            }
            move(to: SessionsState(listing: .listed(offer.shown(sessions)), activity: .idle, notice: state.notice, management: load.management))
        }
    }

    /// Where signing `device` out leads on the account's server: native, the account page's link, withheld, or unknown
    /// until the server's kind was read.
    package func signOutRoute(for device: DeviceId) -> DeviceSignOutRoute {
        state.management.deviceSignOut(of: device)
    }

    /// Shows `listing`, `activity` and `notice`, keeping what the server allows.
    private func show(listing: SessionsListing, activity: SessionsActivity, notice: SessionsNotice?) {
        if activity != .idle {
            actionsBegun += 1
        }
        move(to: SessionsState(listing: listing, activity: activity, notice: notice, management: state.management))
    }

    /// Whether the account is offered `action` (signing out other sessions, renaming this Mac).
    package func availability(of action: AccountAction) -> ActionAvailability {
        capabilities.availability(of: action)
    }

    /// Saves a new name for `device`. A rename that ends while the list is loading asks for the list again: the
    /// running load may have been answered before the rename, and the list read after it is the one shown, so the old
    /// name never comes back with "renamed" beside it (audit once-and-order-2, G5-3).
    package func rename(_ device: DeviceId, to name: String) {
        guard case .idle = state.activity else {
            return
        }
        guard case .offered = availability(of: .renameDevice) else {
            show(listing: state.listing, activity: .idle, notice: .needsFullAccount(.renameDevice))
            return
        }
        show(listing: state.listing, activity: .renaming(device), notice: nil)
        let manager = manager
        let operation: @Sendable () async -> DeviceRename = {
            let outcome = await manager.rename(device, to: name)
            guard case .done = outcome else {
                return DeviceRename(outcome: outcome, reading: .unread)
            }
            return DeviceRename(outcome: outcome, reading: await manager.readBack(device))
        }
        renames.start(limit: Self.limit, operation: operation) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(let rename):
                let readBack: Bool
                if case .read(let name, let lastSeen) = rename.reading {
                    show(listing: Self.listing(state.listing, renaming: device, to: name, lastSeen: lastSeen), activity: state.activity, notice: state.notice)
                    readBack = true
                } else {
                    readBack = false
                }
                ended(.finished(rename.outcome), success: readBack ? .renamed : .renamedNotReadBack)
                if case .done = rename.outcome, !readBack || (!loads.isSettled && state.listing == .loading) {
                    load()
                }
            case .timedOut:
                ended(.timedOut, success: .renamed)
            }
        }
    }

    /// `listing` with `device`'s row showing the server's `name` and `lastSeen`.
    private static func listing(_ listing: SessionsListing, renaming device: DeviceId, to name: UserText?, lastSeen: Date?) -> SessionsListing {
        guard case .listed(let sessions) = listing else {
            return listing
        }
        return .listed(
            sessions.map { session in
                guard session.id == device else {
                    return session
                }
                return DeviceSession(
                    id: session.id, name: name, lastSeen: lastSeen ?? session.lastSeen, isCurrent: session.isCurrent, origin: session.origin,
                    isVerified: session.isVerified)
            })
    }

    /// Asks the user to confirm signing `devices` out; the current session is left out of the request.
    package func requestSignOut(of devices: [DeviceId]) {
        guard case .idle = state.activity, case .listed(let sessions) = state.listing else {
            return
        }
        let others = devices.filter { id in sessions.contains { $0.id == id && !$0.isCurrent } }
        guard !others.isEmpty else {
            return
        }
        guard case .offered = availability(of: .removeOtherDevices) else {
            show(listing: state.listing, activity: .idle, notice: .needsFullAccount(.removeOtherDevices))
            return
        }
        if let withheld = others.lazy.map(signOutRoute(for:)).first(where: { $0 != .native }) {
            show(listing: state.listing, activity: .idle, notice: .signOutNotOffered(withheld))
            return
        }
        show(listing: state.listing, activity: .confirmingSignOut(others), notice: nil)
    }

    /// Leaves the confirmation.
    package func cancelSignOut() {
        guard case .confirmingSignOut = state.activity else {
            return
        }
        show(listing: state.listing, activity: .idle, notice: nil)
    }

    /// The user confirmed: signs the sessions out. When they include an old session of this Mac and leave none the server
    /// still lists, the offer is answered `removed` once the sign-out succeeded, so it is not repeated.
    package func confirmSignOut() {
        guard case .confirmingSignOut(let devices) = state.activity else {
            return
        }
        if let withheld = devices.lazy.map(signOutRoute(for:)).first(where: { $0 != .native }) {
            show(listing: state.listing, activity: .idle, notice: .signOutNotOffered(withheld))
            return
        }
        let answers = Self.removesTheLastOldSessions(devices, in: state.listing)
        show(listing: state.listing, activity: .signingOut(devices), notice: nil)
        let manager = manager
        let running = RunningSignOut(responder: DeadlinePausingResponder(runner: actions, stages: stages))
        let ticket = running.ticket
        let responder = running.responder
        let stop = running.stop
        let stages = stages
        let operation: @Sendable () async -> DeviceManagementOutcome = {
            let outcome = await manager.signOut(devices, ticket: ticket, responder: responder)
            await stages.ended(.signOutDevices)
            // A Stop pressed meanwhile decides: a sign-out it gave up ended with nothing sent, whatever the follow read
            // of a row that went.
            if await stop.withdrawal() == .removed {
                return .cancelledByUser
            }
            guard case .done = outcome, answers else {
                return outcome
            }
            return await manager.answerOldSessions(.removed)
        }
        stoppedSignOut = false
        runningSignOut = running
        // A sign-out is never left behind at its limit: its request may be on its way, or its server may still ask for the
        // password, and an operation nobody follows any more would hold the account-security lane, and every later
        // sign-out, password change and identity change behind it, for good (the fourth audit's A5). Past the limit the
        // pane says it still waits and offers Stop Sign-Out; the time the person spends on the password or single sign-on
        // prompt never counts (`DeadlinePausingResponder`).
        actions.start(
            slowAfter: Self.limit, operation: operation,
            slow: { [weak self] in
                guard let self, case .signingOut = state.activity else {
                    return
                }
                show(listing: state.listing, activity: state.activity, notice: .signOutStillWaiting)
            },
            ended: { [weak self] end in
                guard let self else {
                    return
                }
                if answers, case .finished(.done) = end {
                    offer = .answered
                }
                ended(end, success: .signedOut(count: devices.count))
                load()
            })
    }

    /// Stop Sign-Out, offered once the sign-out ran past its limit: Fabric stops following it and gives it up when
    /// nothing reached the server yet (waiting at its password prompt or behind another account operation), which the
    /// pane then says; one whose request may have reached the server is said to be possibly going through.
    package func stopSignOut() {
        guard case .signingOut = state.activity, state.notice == .signOutStillWaiting, let running = runningSignOut else {
            return
        }
        stoppedSignOut = true
        running.stop.begin()
        running.responder.stop()
        show(listing: state.listing, activity: state.activity, notice: .signOutStopping)
        let manager = manager
        let ticket = running.ticket
        stops.start(limit: Self.limit, operation: { await manager.stopSignOut(ticket) }) { end in
            switch end {
            case .finished(let withdrawal): running.stop.finish(withdrawal)
            case .timedOut: running.stop.finish(nil)
            }
        }
    }

    /// Not Now: answers the old-sessions offer `declined`, so the old sessions of this Mac are not offered again and
    /// show as ordinary sessions while the server lists them.
    package func declineOldSessions() {
        guard case .idle = state.activity, !Self.oldSessions(in: state.listing).isEmpty else {
            return
        }
        show(listing: state.listing, activity: .decliningOldSessions, notice: nil)
        let manager = manager
        actions.start(limit: Self.limit, operation: { await manager.answerOldSessions(.declined) }) { [weak self] end in
            guard let self else {
                return
            }
            if case .finished(.done) = end {
                offer = .answered
            }
            let listing: SessionsListing =
                switch state.listing {
                case .listed(let sessions): .listed(offer.shown(sessions))
                case .loading, .failed: state.listing
                }
            show(listing: listing, activity: state.activity, notice: state.notice)
            ended(end, success: .oldSessionsKept)
        }
    }

    /// Whether signing `devices` out removes the last old sessions of this Mac `listing` offers: they include one of them,
    /// and every one the server still lists. One the server no longer lists is removed already (EI 1.12: deleting it
    /// succeeds, T9, and a 404 counts as removed), so a user who removes them one at a time answers with the last.
    private static func removesTheLastOldSessions(_ devices: [DeviceId], in listing: SessionsListing) -> Bool {
        guard case .listed(let sessions) = listing else {
            return false
        }
        let old = sessions.filter { if case .oldSessionOfThisMac = $0.origin { true } else { false } }
        let stillListed = old.filter { $0.origin == .oldSessionOfThisMac(serverListsIt: true) }.map(\.id)
        return old.contains { devices.contains($0.id) } && stillListed.allSatisfy(devices.contains)
    }

    /// The old sessions of this Mac that `listing` offers.
    private static func oldSessions(in listing: SessionsListing) -> [DeviceId] {
        guard case .listed(let sessions) = listing else {
            return []
        }
        return sessions.filter { if case .oldSessionOfThisMac = $0.origin { true } else { false } }.map(\.id)
    }

    /// Settles the running action.
    private func ended(_ end: RunEnd<DeviceManagementOutcome>, success: SessionsNotice) {
        let stopped = stoppedSignOut
        stoppedSignOut = false
        runningSignOut = nil
        let notice: SessionsNotice =
            switch end {
            case .finished(.done): success
            case .finished(.cancelledByUser): stopped ? .signOutStopped : .cancelled
            case .finished(.failed(let notice)): .failed(notice)
            case .finished(.notOffered(let route)): .signOutNotOffered(route)
            case .finished(.stillListed): .stillListed
            case .finished(.unanswered): .signOutUnanswered
            case .timedOut: .timedOut
            }
        stages.cancel()
        show(listing: state.listing, activity: .idle, notice: notice)
    }
}

/// Whether a sessions pane answered the old-sessions offer.
private enum OldSessionsOfferStanding {
    /// Not yet: the lists show the old sessions as `DeviceManaging` marks them.
    case open
    /// It did (removed or declined): the owner may not have imported the answer yet, so the lists stop offering them here.
    case answered

    /// `sessions` as the pane shows them: unchanged while the offer is open; once answered, an old session the server
    /// lists is an ordinary one and one it no longer lists is left out.
    func shown(_ sessions: [DeviceSession]) -> [DeviceSession] {
        switch self {
        case .open:
            return sessions
        case .answered:
            return sessions.compactMap { session in
                switch session.origin {
                case .listed: session
                case .oldSessionOfThisMac(serverListsIt: true):
                    DeviceSession(
                        id: session.id, name: session.name, lastSeen: session.lastSeen, isCurrent: session.isCurrent, origin: .listed,
                        isVerified: session.isVerified)
                case .oldSessionOfThisMac(serverListsIt: false): nil
                }
            }
        }
    }
}

/// A list and what the server allows, read together.
nonisolated private struct SessionsLoad: Sendable, Equatable {
    /// The list.
    let listing: DeviceListing
    /// What the server allows.
    let management: AccountManagementPolicy
}

/// A rename's end and its read-back.
nonisolated private struct DeviceRename: Sendable, Equatable {
    /// How the rename ended.
    let outcome: DeviceManagementOutcome
    /// The device read back after a successful rename.
    let reading: DeviceReading
}

/// The responder a sign-out asks: the stage sheet, with the sign-out's limit stopped while the person answers its
/// password or single sign-on prompt, so the time spent there never counts against it (the third audit's SE4).
@MainActor
private final class DeadlinePausingResponder: UIAResponder {
    /// The runner whose limit pauses; weak so a closed pane frees it.
    private weak let runner: AttemptRunner<DeviceManagementOutcome>?
    /// The sheet that shows the prompt, asked as the sign-out of devices (`StageFlow.signOutDevices`).
    private let stages: any UIAResponder

    /// A responder pausing `runner`'s limit around `stages`' prompts.
    init(runner: AttemptRunner<DeviceManagementOutcome>, stages: UIAStageModel) {
        self.runner = runner
        self.stages = stages.responder(for: .signOutDevices)
    }

    /// Whether the person stopped the sign-out: a prompt its server asks for afterwards (its request was on its way when
    /// Stop was pressed) is answered Cancel, so the operation ends for real rather than waiting at a prompt nobody sees.
    private var stopped = false

    /// Answers every later prompt Cancel.
    func stop() {
        stopped = true
    }

    /// Shows the prompt and returns the person's answer, the limit stopped meanwhile.
    nonisolated func respond(to request: UIAStageRequest) async -> UIAAnswer {
        await ask(request)
    }

    /// Pauses, asks, counts again; Cancel once stopped.
    @MainActor
    private func ask(_ request: UIAStageRequest) async -> UIAAnswer {
        guard !stopped else {
            return .cancel
        }
        let stages = stages
        guard let runner else {
            return await stages.respond(to: request)
        }
        return await runner.pausingDeadline { await stages.respond(to: request) }
    }
}

/// A running sign-out: the ticket its operation is written under, the prompt it asks through and its stop.
@MainActor
private struct RunningSignOut {
    /// The operation's ticket.
    let ticket = OperationTicket.random()
    /// Its prompt.
    let responder: DeadlinePausingResponder
    /// Its stop.
    let stop = SignOutStop()
}

/// Stop Sign-Out's withdrawal, as the running sign-out reads it once its operation returned: none while Stop was not
/// pressed; the withdrawal once it was, waited for when it is still being written.
nonisolated private final class SignOutStop: Sendable {
    /// Whether Stop was pressed.
    private let begun = Mutex(false)
    /// The withdrawal, once written; nil when it could not be learnt.
    private let answer = TrackedStream<OperationWithdrawal?>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// Stop was pressed.
    func begin() {
        begun.withLock { $0 = true }
    }

    /// The withdrawal was written (nil: its outcome is unknown).
    func finish(_ withdrawal: OperationWithdrawal?) {
        _ = answer.continuation.yield(withdrawal)
        answer.continuation.finish()
    }

    /// The withdrawal, or nil when Stop was not pressed or its outcome is unknown.
    func withdrawal() async -> OperationWithdrawal? {
        guard begun.withLock({ $0 }) else {
            return nil
        }
        for await withdrawal in answer.stream {
            return withdrawal
        }
        return nil
    }
}
