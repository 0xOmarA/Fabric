package import FabricCore
package import FabricStore
package import FabricWork

/// The operations an agent-access client started that wait for the user (agent access 4.7, CR-W12-53 (7), CR-W14-30):
/// every live intent of `.agentAccess` origin whose registered status is `needsUser`, read through the kinds'
/// registrations from committed data, so a park (user-interactive auth, the identity gate) and a record that needs the
/// user (a verification's emoji) read alike, in the app and in the agent.
///
/// The app reads it at every launch to list "Needs you" under each client in Settings > Agents, and the park and record
/// sheets read `attribution(of:)` to say who asked: the client's name and icon, the command's registered preview, and
/// whether the client's grant still covers the operation. A sheet refuses an answer for a client whose access changed
/// since (`coverage == .changed`, agent access 4.6).
///
/// ```swift
/// let parked = ParkedAgentWork(kinds: kinds, clients: directory, grants: grants)
/// for operation in try await parked.operations(of: account, readers: pool) { list(operation) }
/// if case .requested(let attribution) = try await parked.attribution(of: command, account: account, readers: pool) { drawRequestedBy(attribution) }
/// ```
package struct ParkedAgentWork: Sendable {
    /// The registered command kinds.
    private let kinds: RegisteredKinds
    /// Names and icons of measured clients.
    private let clients: any AgentClientDirectory
    /// Whether a client's grant still covers an account.
    private let grants: any AgentGrantCoverage

    /// Parked work over `kinds`, naming clients through `clients` and checking `grants`.
    package init(kinds: RegisteredKinds, clients: any AgentClientDirectory, grants: any AgentGrantCoverage) {
        self.kinds = kinds
        self.clients = clients
        self.grants = grants
    }

    /// The account's agent-origin operations that need the user, oldest first, each with its attribution.
    package func operations(of account: AccountKey, readers: ReaderPool) async throws(StoreFailure) -> [ParkedAgentOperation] {
        let kinds = kinds
        let read = try await readers.read { snapshot throws(StoreFailure) -> [NeedingUser] in
            var needing: [NeedingUser] = []
            for operation in try kinds.agentOperations(in: snapshot) {
                if case .needsUser(let reason) = operation.status {
                    needing.append(NeedingUser(operation: operation, reason: reason, preview: try kinds.preview(of: operation.command, in: snapshot)))
                }
            }
            return needing
        }.value
        var parked: [ParkedAgentOperation] = []
        for needing in read {
            parked.append(
                ParkedAgentOperation(
                    command: needing.operation.command, tool: needing.operation.origin.tool, reason: needing.reason,
                    attribution: await attribution(of: needing.operation.origin, account: account, preview: needing.preview)))
        }
        return parked
    }

    /// Who asked for `command`, when an agent-access client did: what the park and record sheets draw.
    package func attribution(of command: CommandID, account: AccountKey, readers: ReaderPool) async throws(StoreFailure) -> AttributionLookup {
        let kinds = kinds
        let read = try await readers.read { snapshot throws(StoreFailure) -> OriginRead in
            guard case .found(.command(.agentAccess(let origin))) = try IntentRecords.source(of: IntentID(command), in: snapshot) else {
                return .notAgentAccess
            }
            return .agentAccess(origin, try kinds.preview(of: command, in: snapshot))
        }.value
        switch read {
        case .notAgentAccess: return .notRequestedByAnAgent
        case .agentAccess(let origin, let preview): return .requested(await attribution(of: origin, account: account, preview: preview))
        }
    }

    /// The attribution of an operation of `origin`.
    private func attribution(of origin: AgentAccessOrigin, account: AccountKey, preview: PreviewLookup) async -> AgentAttribution {
        AgentAttribution(
            client: origin.client, display: await clients.display(of: origin.client), preview: preview,
            coverage: await grants.coverage(of: origin.client, account: account))
    }
}

/// One operation that waits for the user.
package struct ParkedAgentOperation: Sendable, Hashable {
    /// Its command.
    package let command: CommandID
    /// The tool that started it.
    package let tool: CommandTag
    /// Why it waits and where the app opens it.
    package let reason: NeedsUserReason
    /// Who asked.
    package let attribution: AgentAttribution

    /// An operation from its parts.
    package init(command: CommandID, tool: CommandTag, reason: NeedsUserReason, attribution: AgentAttribution) {
        self.command = command
        self.tool = tool
        self.reason = reason
        self.attribution = attribution
    }
}

/// Who asked for an operation (agent access 4.7, DESIGN 3.24): the "Requested by" block of the park and record sheets.
package struct AgentAttribution: Sendable, Hashable {
    /// The measured client.
    package let client: ClientKey
    /// Its name and icon from its verified row.
    package let display: ClientDisplay
    /// The command's registered preview.
    package let preview: PreviewLookup
    /// Whether the client's grant still covers the operation; a sheet refuses an answer when it changed.
    package let coverage: GrantCoverage

    /// An attribution from its parts.
    package init(client: ClientKey, display: ClientDisplay, preview: PreviewLookup, coverage: GrantCoverage) {
        self.client = client
        self.display = display
        self.preview = preview
        self.coverage = coverage
    }
}

/// Whether an operation was requested by an agent-access client.
package enum AttributionLookup: Sendable, Hashable {
    /// It was; the sheet draws the block.
    case requested(AgentAttribution)
    /// It was not (the user's own work, a notification response): the sheet draws nothing extra.
    case notRequestedByAnAgent
}

/// A client's name and icon as the user approved it (agent access 3.5).
package enum ClientDisplay: Sendable, Hashable {
    /// Its verified row: the display name and the icon file.
    case verified(name: String, icon: ClientIcon)
    /// No verified row names it any more (removed since).
    case unknownClient
}

/// A client's icon.
package enum ClientIcon: Sendable, Hashable {
    /// The icon file of the client's bundle.
    case file(String)
    /// The generic program icon.
    case generic
}

/// Whether a client's grant still covers an account (agent access 4.6).
package enum GrantCoverage: Sendable, Hashable {
    /// The grant that existed when the operation started still covers it.
    case covered
    /// Access was revoked or narrowed since; an answer is refused.
    case changed
}

/// Names measured clients (agent access 3.5): agent access's verified client rows, a fake in tests.
package protocol AgentClientDirectory: Sendable {
    /// The display of `client`.
    func display(of client: ClientKey) async -> ClientDisplay
}

/// Whether grants cover accounts (agent access 4.3, 4.6): agent access's grant readers, a fake in tests.
package protocol AgentGrantCoverage: Sendable {
    /// Whether `client`'s grant still covers `account`.
    func coverage(of client: ClientKey, account: AccountKey) async -> GrantCoverage
}

/// An operation that needs the user, as one snapshot read it.
private struct NeedingUser: Sendable {
    /// The operation.
    let operation: AgentOperation
    /// Why it needs the user.
    let reason: NeedsUserReason
    /// Its preview.
    let preview: PreviewLookup
}

/// An intent's origin as one snapshot read it.
private enum OriginRead: Sendable {
    /// Not an agent-access command.
    case notAgentAccess
    /// An agent-access command with its preview.
    case agentAccess(AgentAccessOrigin, PreviewLookup)
}
