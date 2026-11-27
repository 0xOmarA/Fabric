package import FabricAccount
package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricStore
package import FabricAPI
internal import FabricUI
internal import FabricWork

/// Server administration of other users for a server administrator (`admin.yaml`, `modules/admin.md`; ES 3.1's "Admin
/// UI gated by `m.account_moderation`"): the adapter W14.8's person panel and member rows bind, without views.
///
/// What it offers comes from the account's server facts through the account-management policy (owner decision 15):
/// lock and suspend each only when `m.account_moderation` grants it (an absent capability grants neither), and only for
/// a user of the account's own server, since a server administers only its own users. The current state is read
/// through `AccountReads` (`GET /admin/lock/{userId}`, `GET /admin/suspend/{userId}`), a change runs
/// `edge.adminModeration` in the account's owner through `OwnerOperations`, whose send step asks the policy again, and
/// `whois(of:)` reads `GET /admin/whois/{userId}`. `M_FORBIDDEN` can mean that the caller lost access or the target is
/// another administrator. `M_UNRECOGNIZED` means the server has no such endpoint.
///
/// ```swift
/// let moderation = settings.moderation
/// if await moderation.isOffered(for: spammer) { panel.showModeration(await moderation.state(of: spammer)) }
/// ```
nonisolated package struct AdminModeration: Sendable {
    /// The account's user, whose server is the only one it administers.
    private let user: UserId
    /// What the account's server allows.
    private let permissions: ServerAccountPermissions
    /// The administrator's reads.
    private let reads: AccountReads
    /// The account's operations in its owner.
    private let operations: any RecordingOperationRunner

    /// Administration by `user`'s account: offers from `permissions`, reads through `reads`, changes through
    /// `operations`.
    package init(user: UserId, permissions: ServerAccountPermissions, reads: AccountReads, operations: any RecordingOperationRunner) {
        self.user = user
        self.permissions = permissions
        self.reads = reads
        self.operations = operations
    }

    /// The adapter of one account: its owner's operations, which open a browser step's page through `opener`, and reads
    /// and policy over its stored server facts.
    package static func composed(
        owner: OwnerAccess, readers: ReaderPool, feed: ChangeFeed, sender: any RequestSender, account: AccountKey, access: AccountAccess, user: UserId, homeserver: HomeserverURL,
        opener: any BrowserPageOpener
    ) -> AdminModeration {
        let facts = StoredPolicyFacts(readers: readers, access: access)
        return AdminModeration(
            user: user, permissions: ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account)),
            reads: AccountReads(context: OperationContext(sender: sender, account: account, user: user, homeserver: homeserver, facts: facts)),
            operations: OwnerOperations(
                owner: owner, readers: readers, feed: feed, context: UIAContext(homeserver: homeserver, user: .user(user.rawValue)), opener: opener))
    }

    /// Which administration actions are offered for `target`, or why none is; with `.storedFacts` only from what the
    /// account's store holds about its server (the menus' gate, drawn without asking the server anything), otherwise
    /// reading any fact the store lacks.
    package func availability(for target: UserId, from facts: ModerationFacts = .readMissing) async -> ModerationAvailability {
        guard target.server == user.server else {
            return .notOffered(.remoteUser)
        }
        let policy =
            switch facts {
            case .readMissing: await permissions.policy(trace: TraceID.random())
            case .storedFacts: await permissions.storedPolicy()
            }
        return Self.availability(under: policy)
    }

    /// Checks the server's current grant when the administration sheet opens or retries.
    package func refreshAvailability(for target: UserId) async -> AdminReading<ModerationAvailability> {
        guard target.server == user.server else {
            return .read(.notOffered(.remoteUser))
        }
        do throws(NetworkFailure) {
            let policy = try await permissions.refreshModerationPolicy(trace: TraceID.random())
            return .read(Self.availability(under: policy))
        } catch {
            return .failed(AdminFailure(error))
        }
    }

    /// Reads the independent grants from the same policy for menus and the open sheet.
    private static func availability(under policy: AccountManagementPolicy) -> ModerationAvailability {
        var granted: Set<ModerationKind> = []
        var undetermined = false
        for kind in [ModerationKind.lock, .suspend] {
            switch policy.moderation(kind) {
            case .native: granted.insert(kind)
            case .unknown: undetermined = true
            case .unavailable, .accountManagement: break
            }
        }
        if !granted.isEmpty {
            return .offered(granted)
        }
        return .notOffered(undetermined ? .factsUnknown : .notGranted)
    }

    /// Whether any administration action is offered for `target`: the server grants lock or suspend and `target` is a
    /// user of the account's own server.
    package func isOffered(for target: UserId) async -> Bool {
        if case .offered = await availability(for: target) {
            return true
        }
        return false
    }

    /// Whether `target` is locked and suspended now, each read only where the server grants that action.
    package func state(of target: UserId) async -> AdminReading<ModerationState> {
        guard case .offered(let granted) = await availability(for: target) else {
            return .failed(.notOffered)
        }
        return await state(of: target, granted: granted)
    }

    /// Reads only the state the just-refreshed grant allows.
    package func state(of target: UserId, granted: Set<ModerationKind>) async -> AdminReading<ModerationState> {
        guard target.server == user.server else { return .failed(.notOffered) }
        let trace = TraceID.random()
        do throws(NetworkFailure) {
            let lock: ModerationStatus = granted.contains(.lock) ? .known(try await readSwitch(.lock, of: target, trace: trace)) : .notOffered
            let suspension: ModerationStatus =
                granted.contains(.suspend) ? .known(try await readSwitch(.suspend, of: target, trace: trace)) : .notOffered
            return .read(ModerationState(lock: lock, suspension: suspension))
        } catch {
            return .failed(AdminFailure(error))
        }
    }

    /// Reads one offered value independently of another action or the optional sessions disclosure.
    package func currentSwitch(_ kind: ModerationKind, of target: UserId, granted: Set<ModerationKind>) async -> AdminReading<ModerationSwitch> {
        guard target.server == user.server, granted.contains(kind) else { return .failed(.notOffered) }
        do throws(NetworkFailure) {
            return .read(try await readSwitch(kind, of: target, trace: TraceID.random()))
        } catch {
            return .failed(AdminFailure(error))
        }
    }

    /// Routes a confirmed grant to the corresponding status read.
    private func readSwitch(_ kind: ModerationKind, of target: UserId, trace: TraceID) async throws(NetworkFailure) -> ModerationSwitch {
        switch kind {
        case .lock: try await reads.lock(of: target, trace: trace)
        case .suspend: try await reads.suspension(of: target, trace: trace)
        }
    }

    /// Locks or unlocks `target` (`PUT /admin/lock/{userId}`).
    package func setLocked(_ switching: ModerationSwitch, for target: UserId) async -> AdminActionOutcome {
        await apply(.lock(switching), to: target)
    }

    /// Suspends or unsuspends `target` (`PUT /admin/suspend/{userId}`).
    package func setSuspended(_ switching: ModerationSwitch, for target: UserId) async -> AdminActionOutcome {
        await apply(.suspend(switching), to: target)
    }

    /// `target`'s devices and connections as the server reports them to an administrator.
    package func whois(of target: UserId) async -> AdminReading<WhoIsReport> {
        guard target.server == user.server else {
            return .failed(.notOffered)
        }
        do throws(NetworkFailure) {
            return .read(try await reads.whois(target, trace: TraceID.random()))
        } catch {
            return .failed(AdminFailure(error))
        }
    }

    /// Runs `action` on `target` in the owner; a remote user is refused before anything is queued.
    private func apply(_ action: ModerationAction, to target: UserId) async -> AdminActionOutcome {
        await follow(await record(action, for: target))
    }

    /// Records `action` on `target` in the owner, asking the server nothing: the record of a confirmed act, made before
    /// work that may be cancelled (the quit cancels the window's work in flight), then followed (`follow(_:)`). A remote
    /// user is refused before anything is recorded.
    package func record(_ action: ModerationAction, for target: UserId) async -> AdminRecord {
        guard target.server == user.server else {
            return .ended(.notPermittedByServer)
        }
        let ticket = OperationTicket.random()
        switch await operations.record(AdminModerationOperation(user: target, action: action), ticket: ticket) {
        case .recorded: return .recorded(ticket)
        case .notRecorded(let end): return .ended(AdminActionOutcome(end))
        }
    }

    /// Follows the recorded act `record` to its end.
    package func follow(_ record: AdminRecord) async -> AdminActionOutcome {
        switch record {
        case .recorded(let ticket): AdminActionOutcome(await operations.follow(AdminModerationOperation.self, ticket: ticket, responder: NoChallenge()))
        case .ended(let outcome): outcome
        }
    }
}

/// Where an administration gate takes the server's facts from.
nonisolated package enum ModerationFacts: Sendable, Equatable {
    /// The store, and the server for a fact the store lacks.
    case readMissing
    /// The store alone; a fact it lacks leaves nothing offered.
    case storedFacts
}

/// Which administration actions are offered for one user.
nonisolated package enum ModerationAvailability: Sendable, Equatable {
    /// These actions.
    case offered(Set<ModerationKind>)
    /// None, for this reason.
    case notOffered(ModerationRefusal)
}

/// Why no administration action is offered for a user.
nonisolated package enum ModerationRefusal: Sendable, Equatable {
    /// The user belongs to another server, which this account cannot administer.
    case remoteUser
    /// The server's `m.account_moderation` grants neither lock nor suspend (or is absent).
    case notGranted
    /// The server's capabilities could not be read.
    case factsUnknown
}

/// A user's lock and suspension.
nonisolated package struct ModerationState: Sendable, Equatable {
    /// The lock.
    package let lock: ModerationStatus
    /// The suspension.
    package let suspension: ModerationStatus

    /// A state of its parts.
    package init(lock: ModerationStatus, suspension: ModerationStatus) {
        self.lock = lock
        self.suspension = suspension
    }
}

/// One administration state of a user.
nonisolated package enum ModerationStatus: Sendable, Equatable {
    /// The server says it is on or off.
    case known(ModerationSwitch)
    /// The server does not grant this action, so it was not read.
    case notOffered
}

/// A read of the administration API.
nonisolated package enum AdminReading<Value: Sendable & Equatable>: Sendable, Equatable {
    /// The server answered.
    case read(Value)
    /// It did not, for this reason.
    case failed(AdminFailure)
}

/// Why an administration read or change did not happen.
nonisolated package enum AdminFailure: Sendable, Equatable {
    /// The server forbade the request before the sheet reconciled its current grant (`M_FORBIDDEN`).
    case notAnAdministrator
    /// The server does not serve this endpoint (`M_UNRECOGNIZED`).
    case notSupportedByServer
    /// The server could no longer find an active account for this user.
    case inactiveSubject
    /// Not offered for this user (another server's user, or the capability does not grant it); nothing was sent.
    case notOffered
    /// Any other failure, as the forms say it.
    case connection(ConnectionNotice)

    /// The failure of a read.
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected(.forbidden, _): self = .notAnAdministrator
        case .rejected(.unrecognized, _): self = .notSupportedByServer
        case .rejected(.notFound, _): self = .inactiveSubject
        default: self = .connection(ConnectionNotice(failure))
        }
    }

    /// The failure of an intent's terminal reason.
    init(_ reason: TerminalReason) {
        switch reason {
        case .rejected(let code) where code.rawValue == "M_FORBIDDEN": self = .notAnAdministrator
        case .rejected(let code) where code.rawValue == "M_UNRECOGNIZED": self = .notSupportedByServer
        case .rejected(let code) where code.rawValue == "M_NOT_FOUND": self = .inactiveSubject
        case .notPermittedByServer: self = .notOffered
        default: self = .connection(ConnectionNotice(reason))
        }
    }
}

/// An administration act as recorded in the account's owner.
nonisolated package enum AdminRecord: Sendable, Equatable {
    /// Recorded as the intent this ticket names, to be followed.
    case recorded(OperationTicket)
    /// Not recorded: it ended this way.
    case ended(AdminActionOutcome)
}

/// How an administration change ended.
nonisolated package enum AdminActionOutcome: Sendable, Equatable {
    /// The server applied it.
    case done
    /// The account's server facts withhold it, or the user is another server's: nothing was sent.
    case notPermittedByServer
    /// It failed.
    case failed(AdminFailure)

    /// The outcome of running the operation in the owner.
    init(_ end: OwnerOperationEnd) {
        switch end {
        case .ended(.succeeded): self = .done
        case .ended(.failed(.notPermittedByServer, _)): self = .notPermittedByServer
        case .ended(.failed(let reason, _)): self = .failed(AdminFailure(reason))
        case .ended(.cancelled), .interrupted: self = .failed(.connection(.cancelled))
        case .ended(.authenticationUnavailable(let impasse)): self = .failed(.connection(.authenticationUnavailable(impasse)))
        case .ended(.parked(.accountRestricted)): self = .failed(.connection(.accountRestricted(nil)))
        case .ended(.parked): self = .failed(.connection(.sessionNeedsAttention))
        case .notOwned, .storeUnreadable: self = .failed(.connection(.internalFault))
        }
    }
}

/// The responder of an operation that never asks: administration authenticates with the access token alone.
nonisolated private struct NoChallenge: UIAResponder {
    /// Cancels: a stage asked of an access-token operation is a server's mistake, never something to answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}
