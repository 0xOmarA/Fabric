package import FabricCore
package import FabricJSON
package import FabricStore

/// What decides, at import, whether a connected program's command may still be imported (agent access 4.2, 4.7): a
/// command that needs the person's approval under the program's grant must carry it, whoever queued it and whenever.
/// A build that stored an older form of the grant, or an older build's background part still running after an update,
/// queues commands its own rules let through; this build imports none it would have had to ask about first.
///
/// The importer asks before each page's transaction, so the gate may read other files; it never runs inside the
/// account store's transaction.
package protocol AgentCommandGate: Sendable {
    /// The verdict on each of `commands`, all of `.agentAccess` origin, by command.
    func verdicts(_ commands: [GatedCommand], account: AccountKey) async -> [CommandID: GatedVerdict]
}

/// One program command the gate is asked about.
package struct GatedCommand: Sendable {
    /// The command.
    package let id: CommandID
    /// Its kind.
    package let kind: CommandKindID
    /// Its payload.
    package let payload: JSONValue
    /// The program, tool and arguments that asked for it.
    package let origin: AgentAccessOrigin

    /// A command of its parts.
    package init(id: CommandID, kind: CommandKindID, payload: JSONValue, origin: AgentAccessOrigin) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.origin = origin
    }
}

/// What the gate says of one command.
package enum GatedVerdict: Sendable, Hashable {
    /// It may be imported.
    case admit
    /// It must never run: it is dropped unimported, as a withdrawal drops a command, and reads `cancelled`.
    case refuse
    /// The gate cannot tell now (a file it reads is busy or locked): it stays in the inbox and holds its lane.
    case later
}
