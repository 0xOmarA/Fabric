package import FabricCore
internal import FabricJSON
package import FabricStore
internal import os

/// Removes the live intents of program commands that the import gate would refuse now (agent access 4.2, 4.7): commands
/// an older build imported before this build first owned the account (an older background part acting on a grant it
/// read in its older form, which asks nothing), whose intents still wait to send, for instance offline. The owner runs
/// it once at each acquisition, before its engine starts, so this build sends none of them without the approval it now
/// needs; each reads `cancelled`.
///
/// An intent whose request is under way (its transmission marker `armed`) or was answered (awaiting its observation)
/// stays: it reached the server, and its operation says so. An intent made at a step whose request bytes are fixed at
/// creation (a join, a rename) carries no marker until its request starts, so the store cannot tell whether an older
/// build sent it before it stopped; the owner's rule (nothing reaches other people unasked) decides, and it is removed:
/// this build never sends it, and it reads `cancelled` even in the rare case the older build's request had arrived.
///
/// ```swift
/// let cancelled = await AgentIntentSweep.run(writer: writer, readers: readers, kinds: kinds, gate: gate, account: key, context: contexts, time: time)
/// ```
package enum AgentIntentSweep {
    /// Reads every live intent of a kept program command, asks `gate`, and cancels each it refuses; answers how many
    /// were cancelled. A store that cannot be read or written now cancels nothing, logged, and the import gate still
    /// stands in front of every new command.
    @discardableResult
    package static func run(
        writer: FencedWriter, readers: ReaderPool, kinds: IntentKindRegistry, gate: any AgentCommandGate, account: AccountKey,
        context: WriteContextSource, time: TimeSource
    ) async -> Int {
        let live: [GatedCommand]
        do {
            live = try await readers.read { snapshot throws(StoreFailure) -> [GatedCommand] in
                var commands: [GatedCommand] = []
                for bytes in try snapshot.query(LiveAgentIntentQuery.all, NoBindings()) {
                    guard let id = try? CommandID(bytes: bytes), case .found(let kept) = try AgentCommands.payload(of: id, in: snapshot),
                        case .agentAccess(let origin) = kept.origin, let payload = try? kept.payload.root.value()
                    else {
                        continue
                    }
                    commands.append(GatedCommand(id: id, kind: kept.kind, payload: payload, origin: origin))
                }
                return commands
            }.value
        } catch {
            Log.intents.error("the program intents could not be read for the sweep: \(cases: error)")
            return 0
        }
        guard !live.isEmpty else {
            return 0
        }
        let refused = await gate.verdicts(live, account: account).filter { $0.value == .refuse }.map(\.key)
        guard !refused.isEmpty else {
            return 0
        }
        do {
            let cancelled = try await writer.write(.commandImport(TraceID.random()), context: context.context(on: time)) { txn throws(StoreFailure) -> Int in
                var count = 0
                for id in refused where try Self.remove(IntentID(id), kinds: kinds, in: &txn) {
                    count += 1
                }
                return count
            }.value
            if cancelled > 0 {
                Log.intents.notice("\(cancelled, privacy: .public) program intent(s) cancelled: they lack the approval their grant asks for")
            }
            return cancelled
        } catch {
            Log.intents.error("the refused program intents could not be cancelled: \(cases: error)")
            return 0
        }
    }
}

extension AgentIntentSweep {
    /// Removes intent `id` unless its request is under way or was answered (or the row is gone, settled or of a kind
    /// this build does not know); whether it was removed.
    static func remove(_ id: IntentID, kinds: IntentKindRegistry, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .known = kinds.compatibility(of: header) else {
            return false
        }
        switch header.state {
        case .pending, .parked, .failed: break
        case .awaitingObservation, .succeeded, .cancelled: return false
        }
        if try IntentTransmission.state(of: id, in: txn) == .armed {
            return false
        }
        try IntentWrites.delete(header, kinds: kinds, in: &txn)
        return true
    }
}

/// The command IDs of `agent_command` rows whose intent is live.
private enum LiveAgentIntentQuery: StoreQuery {
    /// Every one.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The command ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT a.command_id FROM agent_command a JOIN intent i ON i.intent_id = a.command_id" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
