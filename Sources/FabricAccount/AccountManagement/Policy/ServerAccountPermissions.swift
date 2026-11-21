package import FabricAPI
package import FabricCore
package import FabricWork
internal import os

/// The account's stored server facts as the account-management policy reads them (ES 1.2.5's `server_facts` row,
/// refreshed by `ServerFactsLoop`). FabricRuntime implements it over the account's readers, so the operations in the
/// owner and the settings in the window read the same row.
package protocol StoredServerFactsSource: Sendable {
    /// The policy of the facts the store holds now: `AccountManagementPolicy.unknown` when it never recorded any or
    /// cannot be read.
    func storedPolicy() async -> AccountManagementPolicy
}

/// The capability reader of EI S6 (owner decision 15): the account-management policy of one account over its stored
/// server facts, with the facts the store does not hold read from the server once instead of guessed.
///
/// The account operations ask it before every request they send (`AccountOperationKind`'s `send` step), so every
/// producer is covered: the settings sheets, notification actions and whatever queues an operation in the future. The
/// app's settings read `policy(trace:)` to offer only what the server allows. Nothing here writes: `ServerFactsLoop`
/// records the facts it fetches, and a fact fetched here only answers the question at hand.
///
/// ```swift
/// let permissions = ServerAccountPermissions(stored: facts, sender: coordinator, scope: .account(key))
/// if case .native = await permissions.policy(trace: .random()).passwordChange { showChangePassword() }
/// ```
package struct ServerAccountPermissions: Sendable {
    /// The stored facts.
    private let stored: any StoredServerFactsSource
    /// Reads the facts the store does not hold.
    private let sender: any RequestSender
    /// Whose token reads them: the account's, or a new guest's before its store exists (`provisional`).
    private let scope: RequestScope

    /// The permissions over `stored`, reading missing facts through `sender` in `scope`.
    package init(stored: any StoredServerFactsSource, sender: any RequestSender, scope: RequestScope) {
        self.stored = stored
        self.sender = sender
        self.scope = scope
    }

    /// The policy the stored facts alone decide, asking the server nothing: a fact the store has no answer for stays
    /// unknown. For a control's gate that is drawn as a menu opens, which must never wait on the server.
    package func storedPolicy() async -> AccountManagementPolicy {
        await stored.storedPolicy()
    }

    /// The policy now: the stored facts, with every fact the store has no answer for read from the server; a fact whose
    /// read fails stays unknown, so its answers are `unknown`, while the facts read before or after it still count.
    package func policy(trace: TraceID) async -> AccountManagementPolicy {
        var policy = await stored.storedPolicy()
        for fact in Self.readingOrder where policy.unansweredFacts.contains(fact) {
            do throws(NetworkFailure) {
                policy = policy.filling(from: try await fetch([fact], trace: trace))
            } catch {
                Log.identity.notice("a server fact could not be read for the account policy: \(cases: error)")
            }
        }
        return policy
    }

    /// Reads the account moderation grant from the server even when its menu used the stored grant.
    package func refreshModerationPolicy(trace: TraceID) async throws(NetworkFailure) -> AccountManagementPolicy {
        try await fetch([.capabilities], trace: trace)
    }

    /// Whether `operation` may be sent now: the stored facts decide when they can; otherwise the facts the store lacks
    /// are read one at a time (`/auth_metadata`, then `/capabilities`, then `/versions`) until the answer is decided, so
    /// an operation reads only what decides it, and a read that fails leaves the question open with that failure,
    /// retried as the request would be.
    package func check<Operation: AccountOperation>(_ operation: Operation, trace: TraceID) async -> PermissionCheck {
        var policy = await stored.storedPolicy()
        for fact in Self.readingOrder where policy.unansweredFacts.contains(fact) {
            if let decided = PermissionCheck(operation.permission(under: policy)) {
                return decided
            }
            do throws(NetworkFailure) {
                policy = policy.filling(from: try await fetch([fact], trace: trace))
            } catch {
                return .unanswered(RemoteFailure(operation: error))
            }
        }
        guard let decided = PermissionCheck(operation.permission(under: policy)) else {
            Log.identity.fault("\(Operation.kindID, privacy: .public) has no answer from a complete account policy")
            return .unanswered(.classified(.localFault))
        }
        return decided
    }

    /// The order the facts are read in: whether the server uses OAuth decides the account actions first, the
    /// capabilities next, and the versions matter only for profile fields.
    private static let readingOrder: [AccountServerFact] = [.authMetadata, .capabilities, .versions]

    /// A policy of `facts` read from the server, every other fact unknown: an endpoint the server does not serve
    /// (`M_UNRECOGNIZED`, 404) is a fact it has none of, as `ServerFactsJob` records it; any other failure is thrown.
    private func fetch(_ facts: Set<AccountServerFact>, trace: TraceID) async throws(NetworkFailure) -> AccountManagementPolicy {
        let options = ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace))
        var versions = Knowledge<SupportedVersions>.unknown(.notYetLoaded)
        var capabilities = Knowledge<ServerCapabilities>.unknown(.notYetLoaded)
        var metadata = Knowledge<AuthServerMetadata>.unknown(.notYetLoaded)
        if facts.contains(.versions) {
            versions = try await read(GetVersions(), scope: scope, options: options)
        }
        if facts.contains(.capabilities) {
            capabilities = try await read(GetCapabilities(), scope: scope, options: options)
        }
        if facts.contains(.authMetadata) {
            metadata = try await read(GetAuthMetadata(), scope: scope, options: options)
        }
        return AccountManagementPolicy(versions: versions, capabilities: capabilities, authMetadata: metadata)
    }

    /// One fact: the server's answer, or none when it does not serve the endpoint.
    private func read<Endpoint: ReadEndpoint>(_ endpoint: Endpoint, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure)
        -> Knowledge<Endpoint.Response>
    {
        do throws(NetworkFailure) {
            return .known(try await sender.read(endpoint, scope: scope, options: options).value)
        } catch {
            switch error {
            case .rejected(.unrecognized, _), .rejected(.notFound, _): return .confirmedAbsent
            default: throw error
            }
        }
    }
}

/// What an operation needs the account's server to allow, from the policy (owner decision 15).
package enum OperationPermission: Sendable, Equatable {
    /// Nothing withholds it.
    case permitted
    /// The server withholds it for this reason; the request is not sent.
    case withheld(ServerRefusal)
    /// The facts that decide it were never read.
    case undetermined

    /// The permission an account action's route gives a native request.
    package init(_ route: AccountActionRoute) {
        switch route {
        case .native: self = .permitted
        case .unavailable(let refusal): self = .withheld(refusal)
        case .accountManagement: self = .withheld(.accountManagementPage)
        case .unknown: self = .undetermined
        }
    }
}

/// Whether an operation's request may leave now.
package enum PermissionCheck: Sendable, Equatable {
    /// It may.
    case permitted
    /// The server withholds it for this reason.
    case withheld(ServerRefusal)
    /// A fact that decides it could not be read; the step fails with this, under the request's retry policy.
    case unanswered(RemoteFailure)

    /// The check a decided permission gives; none while it is undetermined.
    init?(_ permission: OperationPermission) {
        switch permission {
        case .permitted: self = .permitted
        case .withheld(let refusal): self = .withheld(refusal)
        case .undetermined: return nil
        }
    }
}

/// The facts of an account whose store does not exist yet (a guest's creation, EI 1.36): nothing is recorded, so every
/// fact the question needs is read from the server.
package struct NoRecordedServerFacts: StoredServerFactsSource {
    /// No facts.
    package init() {}

    /// `AccountManagementPolicy.unknown`.
    package func storedPolicy() async -> AccountManagementPolicy {
        .unknown
    }
}
