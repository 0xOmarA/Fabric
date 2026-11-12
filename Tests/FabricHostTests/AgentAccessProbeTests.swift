import CryptoKit
import FabricCore
import FabricE2EE
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The agent host's agent-access probes (agent access 17.3, W12.11's part of the probe table): the probe lines name
/// them, `arrivalJournal` reads an account store's journal through the host's probe code, and `servingPlan` and
/// `parkedAgentWork` answer what the standing and `ParkedAgentWork` report.
@Suite(.scratchDirectory)
struct AgentAccessProbeTests {
    /// Each of the four probe names parses to its probe.
    @Test func probeLinesNameTheAgentAccessProbes() throws {
        // Arrange
        let names = ["agentOperations", "arrivalJournal", "parkedAgentWork", "servingPlan"]

        // Act
        let probes = try names.map { name in try HostProbe(arguments: try JSONDocument.parse((["probe": .string(name)] as JSONValue).encoded()).root) }

        // Assert
        #expect(probes.map(\.agentAccessName) == names)
    }

    /// The `agentCommands` probe line names its commands in the order given, each as 32 hex digits (AA-G23's reading);
    /// a line without commands, or with one that is not 32 hex digits, is refused as a bad request naming the probe.
    @Test func agentCommandsProbeLineNamesItsCommandsInOrder() throws {
        // Arrange
        let first = String(repeating: "0a", count: 16)
        let second = String(repeating: "f1", count: 16)
        let parse: (JSONValue) throws -> HostProbe = { line in try HostProbe(arguments: try JSONDocument.parse(line.encoded()).root) }

        // Act
        let named = try parse(["probe": "agentCommands", "commands": [.string(second), .string(first)]])
        let missing = Result { try parse(["probe": "agentCommands"]) }
        let short = Result { try parse(["probe": "agentCommands", "commands": [.string(String(first.dropLast(2)))]]) }
        let notHex = Result { try parse(["probe": "agentCommands", "commands": [.string(String(repeating: "zz", count: 16))]]) }

        // Assert
        guard case .agentCommands(let commands) = named else {
            Issue.record("the line read as \(named)")
            return
        }
        #expect(commands.map(\.description) == [second, first])
        #expect(throws: ControlFailure.badRequest("the agentCommands probe needs command IDs")) { try missing.get() }
        #expect(throws: ControlFailure.badRequest("the agentCommands probe needs command IDs of 32 hex digits")) { try short.get() }
        #expect(throws: ControlFailure.badRequest("the agentCommands probe needs command IDs of 32 hex digits")) { try notHex.get() }
    }

    /// The `agentCommands` probe reads through the kind table the host's agent-access server composed (6.3, AA-G23): a
    /// deletion of devices parked on its UIA challenge, whose kind only the server's (test) table registers, reads with
    /// no kind and no status while no server is attached, and as that kind needing the user once one composed with that
    /// table is, so a probe that read any other table would read it unknown.
    @Test func agentCommandsProbeReadsThroughTheServersKindTable() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "probe-kinds")
        let operation = try await HostAgentAccessAnswerTests.parkedDeletion(in: world)
        let line: JSONValue = ["account": .string(world.account.rawValue), "probe": "agentCommands", "commands": [.string(operation)]]
        let unserved = await world.send("probe", line)
        let kinds = try DeleteDevicesProbe.table()

        // Act
        let serving = try await world.serve { $0.replacing(kinds: kinds) }
        let served = await world.send("probe", line)
        await world.stop(serving)

        // Assert
        let before = unserved[member: "result"][member: "commands"][0]
        let after = served[member: "result"][member: "commands"][0]
        #expect(before[member: "command"] == .string(operation))
        #expect(before[member: "kind"] == .null)
        #expect(before[member: "status"] == .null)
        #expect(before[member: "intent"][member: "state"] == "parked")
        #expect(after[member: "kind"] == "account.deleteDevices")
        #expect(after[member: "status"] == "needsUser")
        #expect(after[member: "intent"][member: "state"] == "parked")
    }

    /// An account store whose journal holds a placement still waiting for its highlight and a gap: the probe answers
    /// the epoch in hex, the oldest sequence, the settled watermark held before the waiting row, and both rows with
    /// their sources and flags by name.
    @Test func arrivalJournalProbeReadsTheEpochWatermarkAndRows() async throws {
        // Arrange
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "probe")), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = ProbeKeys()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: ObservedHomeserverClockStandIn())
        let room = try RoomId("!probe:example.org")
        let body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void = { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let event = try txn.intern(try! EventId("$waiting"), receivedIn: roomNid).nid
            try journal.recordPlaced(
                ArrivalPlacement(
                    room: roomNid, event: event, type: "m.room.message", sender: try txn.intern(try! UserId("@alice:example.org")), stateKey: nil,
                    ownMembership: false, flags: ArrivalFlags(), mention: .pending, serverTimestamp: nil),
                in: &txn)
            try journal.recordGap(room: roomNid, in: &txn)
        }
        _ = try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: .now, receivedAt: .now), body).value
        await writer.release()
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        let own = OwnDevice(user: try UserId("@me:example.org"), device: try DeviceId("PROBE"), account: store.account)

        // Act
        let answer = try await readers.read { snapshot throws(StoreFailure) in try HostProbes.answer(.arrivalJournal, own: own, in: snapshot) }.value

        // Assert
        guard case .object(let fields) = answer, case .string(let epoch)? = fields["epoch"], case .array(let rows)? = fields["rows"] else {
            Issue.record("unexpected answer \(answer)")
            return
        }
        #expect(epoch.count == 32)
        #expect(fields["oldest"] == .number(JSONNumber(Int64(1))))
        #expect(fields["watermark"] == .number(JSONNumber(Int64(0))))
        let members = rows.map { row -> JSONObject in
            if case .object(let object) = row {
                return object
            }
            return JSONObject()
        }
        #expect(members.map { $0["source"] } == [.string("roomEvent"), .string("gap")])
        #expect(members.first?["flags"] == .array([.string("highlightPending")]))
        #expect(members.first?["event"] == .string("$waiting"))
    }

    /// Each plan the standing can report reads back by name: none yet, idle with its reason, owning only the demanded
    /// accounts silently, and stop with the dormancy.
    @Test func servingPlanProbeNamesEveryPlan() throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let reports: [ReportedPlan] = [
            .none, .plan(.idle(.noAccounts)), .plan(.own(OwnershipPlan(scope: .only([account]), posting: .silent))), .plan(.own(.everyOwnable)),
            .plan(.stop(.userTurnedOff)),
        ]

        // Act
        let answers = reports.map(HostProbes.servingPlan)

        // Assert
        #expect(
            answers == [
                ["plan": "none"], ["plan": "idle", "reason": "noAccounts"],
                ["plan": "own", "scope": [.string(account.rawValue)], "posting": "silent"], ["plan": "own", "scope": "everyOwnable", "posting": "standard"],
                ["plan": "stop", "reason": "userTurnedOff"],
            ])
    }

    /// A parked operation reads back with its command, tool, wait and its "Requested by" block: the client, the client's
    /// name and icon, the command's preview and whether its grant still covers it.
    @Test func parkedAgentWorkProbeNamesEachAttribution() throws {
        // Arrange
        let command = CommandID.random()
        let other = CommandID.random()
        let client = try ClientKey(bytes: Array(repeating: 5, count: 16))
        let removed = try ClientKey(bytes: Array(repeating: 6, count: 16))
        let room = try RoomId("!room:example.org")
        let preview = CommandPreview(
            rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Message", value: .messageContent)],
            stepLine: .line("This sends a message."))
        let operations = [
            ParkedAgentOperation(
                command: command, tool: try CommandTag("fixture_uia"),
                reason: NeedsUserReason(
                    wait: .forYouInFabric, sentence: "Fabric needs you.", destination: .parkedIntent(command), answer: .parkSheet(.interactiveAuthRequired)),
                attribution: AgentAttribution(
                    client: client, display: .verified(name: "Claude Code", icon: .file("/Applications/Claude.app/icon.icns")), preview: .preview(preview),
                    coverage: .covered)),
            ParkedAgentOperation(
                command: other, tool: try CommandTag("fixture_uia"),
                reason: NeedsUserReason(
                    wait: .forYouInFabric, sentence: "Fabric needs you.", destination: .parkedIntent(other), answer: .parkSheet(.interactiveAuthRequired)),
                attribution: AgentAttribution(client: removed, display: .unknownClient, preview: .unavailable, coverage: .changed)),
        ]

        // Act
        let answer = HostProbes.parkedAgentWork(operations)

        // Assert
        #expect(
            answer == [
                "operations": [
                    [
                        "command": .string(command.description), "tool": "fixture_uia", "wait": "for_you_in_fabric", "client": .string(client.hex),
                        "clientName": "Claude Code", "icon": "/Applications/Claude.app/icon.icns",
                        "preview": [
                            "rows": [["label": "Conversation", "value": "!room:example.org"], ["label": "Message", "value": "message"]],
                            "stepLine": "This sends a message.",
                        ],
                        "coverage": "covered",
                    ],
                    [
                        "command": .string(other.description), "tool": "fixture_uia", "wait": "for_you_in_fabric", "client": .string(removed.hex),
                        "clientName": nil, "icon": nil, "preview": "unavailable", "coverage": "changed",
                    ],
                ]
            ])
    }
}

extension HostProbe {
    /// The probe name of an agent-access probe, `nil` for any other.
    var agentAccessName: String? {
        switch self {
        case .agentOperations: "agentOperations"
        case .arrivalJournal: "arrivalJournal"
        case .parkedAgentWork: "parkedAgentWork"
        case .servingPlan: "servingPlan"
        default: nil
        }
    }
}

/// A sealing key source holding one fixed key.
final class ProbeKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric host probe tests".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        guard let key else {
            return .unavailable(.locked)
        }
        return .available(key)
    }
}

/// A homeserver clock that has observed nothing.
struct ObservedHomeserverClockStandIn: FabricE2EE.HomeserverClock {
    /// Unknown.
    func now() -> Knowledge<ServerInstant> {
        .unknown(.notYetLoaded)
    }
}
