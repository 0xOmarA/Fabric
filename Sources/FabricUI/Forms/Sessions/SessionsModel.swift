package import FabricPresentation
package import FabricAccount
internal import FabricAPI
package import FabricCore
package import Foundation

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

    /// A session of its parts.
    package init(id: DeviceId, name: UserText?, lastSeen: Date?, isCurrent: Bool, origin: SessionOrigin = .listed) {
        self.id = id
        self.name = name
        self.lastSeen = lastSeen
        self.isCurrent = isCurrent
        self.origin = origin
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
}

/// Lists, renames and signs out sessions: the app role runs the account operations (EI 1.34), answering the
/// authentication prompt of a sign-out through `responder`.
nonisolated package protocol DeviceManaging: Sendable {
    /// The account's sessions.
    func list() async -> DeviceListing
    /// Gives `device` a new name.
    func rename(_ device: DeviceId, to name: String) async -> DeviceManagementOutcome
    /// Signs `devices` out, with the user's authentication.
    func signOut(_ devices: [DeviceId], responder: any UIAResponder) async -> DeviceManagementOutcome
    /// Records the user's answer to the offer of the old sessions of this Mac (`edge.deviceManagement`'s
    /// `answerOldSessions`), so it is not repeated.
    func answerOldSessions(_ answer: OldSessionsAnswer) async -> DeviceManagementOutcome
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
}

/// What the sessions pane shows.
nonisolated package struct SessionsState: Sendable, Equatable {
    /// The list.
    package let listing: SessionsListing
    /// What runs.
    package let activity: SessionsActivity
    /// How the last action ended.
    package let notice: SessionsNotice?
}

/// The model of Settings → Accounts → Sessions (ES 1.8.11, 1.4.5): the account's sessions with rename and sign-out.
///
/// Signing out other sessions asks for confirmation naming how many, and runs through the account operation with the
/// authentication sheet; the current session is never offered for sign-out here (that is the account's logout, a flow
/// of its own). On a server that delegates to OAuth the pane shows the account-management link instead
/// (`AccountManagementLinks`).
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
    private let loads: AttemptRunner<DeviceListing>
    /// Bounds renames and sign-outs.
    private let actions: AttemptRunner<DeviceManagementOutcome>
    /// Whether this pane answered the old-sessions offer.
    private var offer = OldSessionsOfferStanding.open
    /// What the account may do: a guest renames this Mac but signs out no other session (ES 1.4.7).
    private let capabilities: LiveCapabilities

    /// A pane over `manager`, with `stages` for authentication prompts, for an account of `capabilities` (a full
    /// account's unless said otherwise).
    package init(
        manager: any DeviceManaging, stages: UIAStageModel, capabilities: LiveCapabilities = LiveCapabilities(.member),
        time: TimeSource
    ) {
        self.manager = manager
        self.capabilities = capabilities
        self.stages = stages
        loads = AttemptRunner(time: time)
        actions = AttemptRunner(time: time)
        super.init(SessionsState(listing: .loading, activity: .idle, notice: nil))
        settles(on: loads)
        settles(on: actions)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        loads.runningTasks + actions.runningTasks
    }

    /// Requests the list.
    package func load() {
        move(to: SessionsState(listing: .loading, activity: state.activity, notice: state.notice))
        let manager = manager
        loads.start(limit: Self.limit, operation: { await manager.list() }) { [weak self] end in
            guard let self else {
                return
            }
            let listing: SessionsListing =
                switch end {
                case .finished(.listed(let sessions)): .listed(offer.shown(sessions))
                case .finished(.failed(let notice)): .failed(notice)
                case .timedOut: .failed(.noAnswer)
                }
            move(to: SessionsState(listing: listing, activity: state.activity, notice: state.notice))
        }
    }

    /// Whether the account is offered `action` (signing out other sessions, renaming this Mac).
    package func availability(of action: AccountAction) -> ActionAvailability {
        capabilities.availability(of: action)
    }

    /// Saves a new name for `device`.
    package func rename(_ device: DeviceId, to name: String) {
        guard case .idle = state.activity else {
            return
        }
        guard case .offered = availability(of: .renameDevice) else {
            move(to: SessionsState(listing: state.listing, activity: .idle, notice: .needsFullAccount(.renameDevice)))
            return
        }
        move(to: SessionsState(listing: state.listing, activity: .renaming(device), notice: nil))
        let manager = manager
        actions.start(limit: Self.limit, operation: { await manager.rename(device, to: name) }) { [weak self] end in
            self?.ended(end, success: .renamed)
        }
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
            move(to: SessionsState(listing: state.listing, activity: .idle, notice: .needsFullAccount(.removeOtherDevices)))
            return
        }
        move(to: SessionsState(listing: state.listing, activity: .confirmingSignOut(others), notice: nil))
    }

    /// Leaves the confirmation.
    package func cancelSignOut() {
        guard case .confirmingSignOut = state.activity else {
            return
        }
        move(to: SessionsState(listing: state.listing, activity: .idle, notice: nil))
    }

    /// The user confirmed: signs the sessions out. When they include an old session of this Mac and leave none the server
    /// still lists, the offer is answered `removed` once the sign-out succeeded, so it is not repeated.
    package func confirmSignOut() {
        guard case .confirmingSignOut(let devices) = state.activity else {
            return
        }
        let answers = Self.removesTheLastOldSessions(devices, in: state.listing)
        move(to: SessionsState(listing: state.listing, activity: .signingOut(devices), notice: nil))
        let manager = manager
        let stages = stages
        let operation: @Sendable () async -> DeviceManagementOutcome = {
            let outcome = await manager.signOut(devices, responder: stages)
            guard case .done = outcome, answers else {
                return outcome
            }
            return await manager.answerOldSessions(.removed)
        }
        actions.start(limit: Self.limit, operation: operation) { [weak self] end in
            if answers, case .finished(.done) = end {
                self?.offer = .answered
            }
            self?.ended(end, success: .signedOut(count: devices.count))
            self?.load()
        }
    }

    /// Not Now: answers the old-sessions offer `declined`, so the old sessions of this Mac are not offered again and
    /// show as ordinary sessions while the server lists them.
    package func declineOldSessions() {
        guard case .idle = state.activity, !Self.oldSessions(in: state.listing).isEmpty else {
            return
        }
        move(to: SessionsState(listing: state.listing, activity: .decliningOldSessions, notice: nil))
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
            move(to: SessionsState(listing: listing, activity: state.activity, notice: state.notice))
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
        let notice: SessionsNotice =
            switch end {
            case .finished(.done): success
            case .finished(.cancelledByUser): .cancelled
            case .finished(.failed(let notice)): .failed(notice)
            case .timedOut: .timedOut
            }
        stages.cancel()
        move(to: SessionsState(listing: state.listing, activity: .idle, notice: notice))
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
                    DeviceSession(id: session.id, name: session.name, lastSeen: session.lastSeen, isCurrent: session.isCurrent, origin: .listed)
                case .oldSessionOfThisMac(serverListsIt: false): nil
                }
            }
        }
    }
}
