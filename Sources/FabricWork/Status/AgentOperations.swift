package import FabricStore

/// One live operation an agent-access client started (agent access 4.7): its command, the origin naming the client and
/// tool, and its status read through the kind's registration.
package struct AgentOperation: Sendable, Hashable {
    /// The command, which is the intent's identity.
    package let command: CommandID
    /// The intent kind.
    package let kind: IntentKindID
    /// The client, tool and argument digest.
    package let origin: AgentAccessOrigin
    /// The status.
    package let status: KindStatus

    /// An operation from its parts.
    package init(command: CommandID, kind: IntentKindID, origin: AgentAccessOrigin, status: KindStatus) {
        self.command = command
        self.kind = kind
        self.origin = origin
        self.status = status
    }
}

extension RegisteredKinds {
    /// Every live intent of agent-access origin in `snapshot`, with its status, oldest first (the source of
    /// `ParkedAgentWork` and of agent access's demand rule, agent access 2.4, 4.7).
    package func agentOperations(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [AgentOperation] {
        var operations: [AgentOperation] = []
        for header in try snapshot.query(IntentHeaderQuery.live, NoBindings()) {
            guard case .found(.command(.agentAccess(let origin))) = try IntentRecords.source(of: header.id, in: snapshot),
                let command = try? CommandID(bytes: header.id.bytes)
            else {
                continue
            }
            operations.append(AgentOperation(command: command, kind: header.kind, origin: origin, status: try status(of: header, command: command, in: snapshot)))
        }
        return operations
    }

    /// The command kind whose intents are of `kind`, when a registration names it (agent access 6.3: an operation's kind
    /// for the cancel route while only its intent shows it).
    package func commandKind(ofIntentKind kind: IntentKindID) -> CommandKindID? {
        byIntentKind[kind]?.commandKind
    }

    /// The preview of the imported command `command` of intent kind `kind`, as its kind reads it from the intent.
    package func preview(of command: CommandID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let header) = try IntentRecords.header(of: IntentID(command), in: snapshot), let registration = byIntentKind[header.kind] else {
            return .unavailable
        }
        return try registration.preview(of: header, in: snapshot)
    }
}
