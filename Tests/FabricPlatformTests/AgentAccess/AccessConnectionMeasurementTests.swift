import FabricAccount
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricPlatform
import Foundation
import Synchronization
import Testing

/// AA-T27's legs of the production connection (agent access 3.4, 3.5): `XPCAccessConnection` measures its peer from
/// the process table and then watches the measured parent with a real process source, so the client's exit ends the
/// connection even while the bridge stays.
@Suite
struct AccessConnectionMeasurementTests {
    /// The bridge's parent is measured as the client; when that real process exits, the bridge's outstanding receive
    /// is answered with `close(clientExited)` and the connection's frames end, although the bridge (here a pid the
    /// table invents) never went away.
    @Test func measuredParentsExitClosesTheConnection() async throws {
        // Arrange
        let client = Process()
        client.executableURL = URL(filePath: "/bin/sleep")
        client.arguments = ["600"]
        try client.run()
        defer {
            if client.isRunning {
                client.terminate()
            }
        }
        let clientPID = client.processIdentifier
        let bridgePID: Int32 = 2_000_000_001
        let table = TwoProcessTable(bridge: bridgePID, client: clientPID)
        let connection = XPCAccessConnection(pid: bridgePID, table: table, bundles: NoBundles())
        let hello = BridgeHello(mode: .standard, parent: clientPID, relay: RelayIdentity.random(), resumed: false)
        let toBridge = OneAnswer<Data>()

        // Act
        let measurement = await connection.peer(for: hello)
        let received = await withTaskCancellationHandler {
            await toBridge.wait {
                connection.receive { data in
                    toBridge.give(data)
                }
                client.terminate()
            }
        } onCancel: {
            toBridge.give(Data())
        }
        var framesAfterExit = 0
        for await _ in connection.frames {
            framesAfterExit += 1
        }

        // Assert
        guard case .measured(let measured)? = measurement.principal as? ClientMeasurement else {
            Issue.record("the client was not measured: \(measurement.principal)")
            return
        }
        #expect(measured.process.pid == clientPID)
        var bodies = FrameBodies()
        let frames = try bodies.consume(received).map { try FrameCodec.decode(AgentFrame.self, from: $0) }
        #expect(frames == [.close(.clientExited)])
        #expect(framesAfterExit == 0)
    }
}

/// AA-T12's outbound-queue edge (agent access 12.2): what `XPCAccessConnection` queues for a bridge that stopped
/// receiving.
struct AccessConnectionQueueTests {
    /// With the bridge not receiving, a 6 MiB answer queued as chunks is the line being written and is not counted;
    /// behind it, as many frames as fit in 2 MiB queue, the next one ends the connection, and nothing is queued after.
    @Test func outboundQueueEndsTheConnectionPastTwoMebibytesBehindTheLineBeingWritten() async throws {
        // Arrange
        let connection = XPCAccessConnection(pid: 11, table: TwoProcessTable(bridge: 11, client: 10), bundles: NoBundles())
        let chunk = AgentFrame.lineChunk(bytes: Data(repeating: 0x61, count: 256 * 1_024))
        let behind = AgentFrame.line(bytes: Data(repeating: 0x62, count: 64 * 1_024), settles: nil)
        let fitting = MCPLimits.outboundQueueBytes / (try FrameCodec.encode(behind).count)
        for _ in 0..<(MCPLimits.standard.outboundLineBytes / (256 * 1_024)) {
            try await connection.send(chunk)
        }
        try await connection.send(.lineEnd(settles: nil))

        // Act
        var accepted = 0
        var ended = false
        while !ended, accepted <= fitting {
            do {
                try await connection.send(behind)
                accepted += 1
            } catch {
                ended = true
            }
        }
        let afterwards = await Self.sends(.received(seq: LineSequence(1)), on: connection)

        // Assert
        #expect(accepted == fitting)
        #expect(ended)
        #expect(!afterwards)
    }

    /// Whether `frame` was queued on `connection`.
    private static func sends(_ frame: AgentFrame, on connection: XPCAccessConnection) async -> Bool {
        do {
            try await connection.send(frame)
            return true
        } catch {
            return false
        }
    }
}

/// The listener's side of the requirement and the admission (agent access 3.4, 3.5; AA-P2, AA-P11).
struct AccessListenerRequirementTests {
    /// The requirement on connecting code names the helper's identifier, Apple's anchor and the listening process's
    /// own team; without a team (an ad-hoc build) only the identifier.
    @Test func helperRequirementNamesTheListenersOwnTeam() {
        // Arrange
        let signed = OwnCodeTable(team: "FABRIC0001")
        let adHoc = OwnCodeTable(team: nil)

        // Act
        let service = Channel.tests.bundleIdentifier + ".mcp"
        let teamRequirement = XPCAccessListener.helperRequirement(service: service, table: signed)
        let bareRequirement = XPCAccessListener.helperRequirement(service: service, table: adHoc)

        // Assert
        #expect(teamRequirement == #"identifier "\#(service)" and anchor apple generic and certificate leaf[subject.OU] = "FABRIC0001""#)
        #expect(bareRequirement == #"identifier "\#(service)""#)
    }

    /// The listener's own signature cannot be read (the bundle on disk changed under the running agent): that proves
    /// nothing about this build, so the requirement is one no code meets, never the identifier-only requirement of an
    /// ad-hoc build that any same-user program signed ad hoc as the helper would meet.
    @Test func anUnreadableOwnSignatureGivesARequirementNoCodeMeets() {
        // Arrange
        let unreadable = UnreadableCodeTable()

        // Act
        let service = Channel.tests.bundleIdentifier + ".mcp"
        let requirement = XPCAccessListener.helperRequirement(service: service, table: unreadable)

        // Assert
        #expect(requirement == "never")
        #expect(requirement != #"identifier "\#(service)""#)
    }

    /// A peer that could not be measured is closed as unidentifiable; a measured one is served.
    @Test func onlyAMeasuredPeerIsAdmitted() {
        // Arrange
        let unmeasured = PeerMeasurement(principal: ClientMeasurement.unidentifiable(.parentMismatch))
        let measured = PeerMeasurement(principal: ClientMeasurer(table: TwoProcessTable(bridge: 11, client: 10), bundles: NoBundles()).measure(
            peer: ProcessID(pid: 11, started: ProcessStart(seconds: 300, microseconds: 0)), declaredParent: 10))

        // Act
        let refused = XPCAccessListener.admitMeasuredOnly(unmeasured)
        let admitted = XPCAccessListener.admitMeasuredOnly(measured)

        // Assert
        guard case .close(let reason) = refused else {
            Issue.record("an unmeasured peer was served")
            return
        }
        #expect(reason == .unidentifiable)
        guard case .serve = admitted else {
            Issue.record("a measured peer was refused: \(measured.principal)")
            return
        }
    }
}

/// A process table in which every pid runs the same code, signed by `team` or ad hoc.
private struct OwnCodeTable: ProcessTable {
    /// The team, if any.
    let team: String?

    /// Any process.
    func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        ProcessRecord(pid: pid, parent: 1, started: ProcessStart(seconds: 1, microseconds: 0))
    }

    /// The same code for every pid.
    func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        CodeRecord(
            trust: .other, team: team.map(TeamIdentifier.init), identifier: SigningIdentifier(Channel.tests.bundleIdentifier),
            cdhash: CodeDirectoryHash(bytes: Array(repeating: 1, count: 20)), executable: ExecutablePath("/Fabric"), hardenedRuntime: false)
    }
}

/// A process table that can read no process's code.
private struct UnreadableCodeTable: ProcessTable {
    /// Any process.
    func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        ProcessRecord(pid: pid, parent: 1, started: ProcessStart(seconds: 1, microseconds: 0))
    }

    /// Never readable.
    func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        throw .unreadable
    }
}

/// A process table with two processes: the bridge (hardened, signed as the helper) and its parent, a signed
/// command-line client whose own parent is a third, signed process; every other pid is gone.
private struct TwoProcessTable: ProcessTable {
    /// The bridge's pid.
    let bridge: Int32
    /// The client's pid, a real process.
    let client: Int32
    /// The client's parent, an invented pid.
    private let launcher: Int32 = 2_000_000_002

    /// The records: the launcher started first, then the client, then the bridge.
    func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        switch pid {
        case launcher: ProcessRecord(pid: pid, parent: 1, started: ProcessStart(seconds: 100, microseconds: 0))
        case client: ProcessRecord(pid: pid, parent: launcher, started: ProcessStart(seconds: 200, microseconds: 0))
        case bridge: ProcessRecord(pid: pid, parent: client, started: ProcessStart(seconds: 300, microseconds: 0))
        default: throw .gone
        }
    }

    /// The codes: the hardened helper, a Developer ID command-line client, and a launcher of another team.
    func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        switch pid {
        case bridge: Self.record(Channel.tests.bundleIdentifier + ".mcp", team: "FABRIC0001", path: "/Applications/Fabric.app/Contents/Helpers/fabric-mcp")
        case client: Self.record("com.example.agent", team: "AGENT00001", path: "/usr/local/bin/agent")
        case launcher: Self.record("com.example.launcher", team: "LAUNCH0001", path: "/usr/local/bin/launcher")
        default: throw .gone
        }
    }

    /// Developer ID code with the hardened runtime.
    private static func record(_ identifier: String, team: String, path: String) -> CodeRecord {
        CodeRecord(
            trust: .developerIDOrAppStore, team: TeamIdentifier(team), identifier: SigningIdentifier(identifier),
            cdhash: CodeDirectoryHash(bytes: Array(repeating: 0xAB, count: 20)), executable: ExecutablePath(path), hardenedRuntime: true)
    }
}

/// No executable is inside a bundle.
private struct NoBundles: BundleReader {
    /// None.
    func bundle(containing executable: ExecutablePath) -> BundleFacts? {
        nil
    }

    /// Unreadable.
    func fuses(_ frameworkBinary: String) -> FuseState {
        .unreadable
    }
}
