import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
@testable import FabricWork
import Synchronization
import Testing

/// The importer's gate of program commands (agent access 4.2, 4.7; `AgentCommandGate`): a program's command the gate
/// refuses is dropped unimported and reads `cancelled`, as a withdrawn one does; one it cannot judge yet stays in the
/// inbox and holds its lane, with the command behind it on that lane waiting too; one it admits is imported; and the
/// person's own commands are never put to it.
@Suite(.scratchDirectory)
struct CommandImportGateTests {
    /// Of three program sends in three rooms and the person's send, the refused one is dropped and marked withdrawn, the
    /// unjudged one and the person's send behind it on its lane stay in the inbox, and the admitted one is imported; the
    /// gate is asked about the three program commands alone. Once the gate admits the unjudged one, it and the send
    /// behind it are imported in order.
    @Test func refusedIsDroppedUnjudgedWaitsAndAdmittedIsImported() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(inbox: inbox, account: fixture.account, role: .agent, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let origin = try OriginCase.agentAccess.origin()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let roomT = try RoomId("!t:fabric.test")
        let refused = try Command(SendCommand(room: roomR, body: "refused", txnId: .generate()), lane: .serial(.room(roomR)), origin: origin)
        let unjudged = try Command(SendCommand(room: roomS, body: "unjudged", txnId: .generate()), lane: .serial(.room(roomS)), origin: origin)
        let behind = try Command(SendCommand(room: roomS, body: "the person's, behind it", txnId: .generate()), lane: .serial(.room(roomS)), origin: .ui)
        let admitted = try Command(SendCommand(room: roomT, body: "admitted", txnId: .generate()), lane: .serial(.room(roomT)), origin: origin)
        for command in [refused, unjudged, behind, admitted] {
            _ = try await submitter.submit(command)
        }
        let gate = ScriptedGate([refused.id: .refuse, unjudged.id: .later, admitted.id: .admit])
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds), time: ManualTimeSource().timeSource, agentGate: gate,
            account: fixture.account)

        // Act
        let first = try await importer.importPending()
        let left = try await readableRows(inbox).map(\.id)
        let intents = try await owner.allIntents().map(\.id)
        let withdrawn = try await owner.readers.read { snapshot throws(StoreFailure) in
            try [refused.id, unjudged.id, admitted.id].map { id throws(StoreFailure) in try WithdrawnCommands.isWithdrawn(id, in: snapshot) }
        }.value
        gate.set(unjudged.id, .admit)
        let second = try await importer.importPending()
        let laneS = try await owner.allIntents().filter { [IntentID(unjudged.id), IntentID(behind.id)].contains($0.id) }.sorted { $0.lane.position < $1.lane.position }

        // Assert
        #expect(first.imported == [admitted.id])
        #expect(left == [unjudged.id, behind.id])
        #expect(intents == [IntentID(admitted.id)])
        #expect(withdrawn == [true, false, false])
        #expect(gate.asked.first == [refused.id, unjudged.id, admitted.id])
        #expect(second.imported == [unjudged.id, behind.id])
        #expect(laneS.map(\.id) == [IntentID(unjudged.id), IntentID(behind.id)])
    }
}

/// A gate answering each command as the test scripts it (`admit` when unscripted), recording what it was asked.
final class ScriptedGate: AgentCommandGate {
    /// The verdicts by command.
    private let verdicts: Mutex<[CommandID: GatedVerdict]>
    /// The commands of each call, in the inbox's order.
    private let calls = Mutex<[[CommandID]]>([])

    /// A gate of `verdicts`.
    init(_ verdicts: [CommandID: GatedVerdict]) {
        self.verdicts = Mutex(verdicts)
    }

    /// Scripts `id`'s verdict.
    func set(_ id: CommandID, _ verdict: GatedVerdict) {
        verdicts.withLock { $0[id] = verdict }
    }

    /// The commands of each call.
    var asked: [[CommandID]] {
        calls.withLock { $0 }
    }

    /// The scripted verdicts.
    func verdicts(_ commands: [GatedCommand], account: AccountKey) async -> [CommandID: GatedVerdict] {
        calls.withLock { $0.append(commands.map(\.id)) }
        let scripted = verdicts.withLock { $0 }
        return Dictionary(uniqueKeysWithValues: commands.map { ($0.id, scripted[$0.id] ?? .admit) })
    }
}
