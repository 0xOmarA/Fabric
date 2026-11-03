import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// A command call's line is acknowledged before the agent acts on it (agent access 3.3, 6.3): the access server behind
/// a connection server, the call's `onDrop` acknowledgement is on the connection before the call's plan has finished,
/// so before the gateway writes the `access_operation` row or submits to the inbox; a bridge that loses the agent then
/// replays the line, whose line identity names the same command.
@Suite(.scratchDirectory)
struct LineAcknowledgementTests {
    /// The call's plan is held at a gate while a second line is answered at once. Its acknowledgement is among the
    /// frames before that answer, nothing was recorded or submitted yet, and once the gate opens the index row and the
    /// submission follow the acknowledgement and precede the call's answer.
    @Test func commandLineIsAcknowledgedBeforeItsIndexRowAndSubmission() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try AccessCatalog { GatedProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let connection = RecordingConnection(trace: world.trace)
        let connectionServer = ConnectionServer(connection: connection, handler: server, limits: .standard, number: 1) { _ in .serve }
        let gate = PlanGate()
        var frames = connection.sent.makeAsyncIterator()

        // Act
        let (beforeOtherAnswer, full) = await withTaskGroup(of: Void.self) { group -> ([String], [String]) in
            group.addTask { await PlanGate.$current.withValue(gate) { await connectionServer.run() } }
            connection.push(.hello(BridgeHello(mode: .standard, parent: 1234, relay: RelayIdentity.random(), resumed: false)))
            connection.line(1, Self.call)
            connection.line(2, Self.unknownMethod)
            await Self.read(&frames, untilAnswerTo: 2)
            let beforeOtherAnswer = world.trace.all
            gate.open()
            await Self.read(&frames, untilAnswerTo: 1)
            connection.drop()
            await group.waitForAll()
            return (beforeOtherAnswer, world.trace.all)
        }

        // Assert
        #expect(beforeOtherAnswer.contains("frame onDrop 1"))
        #expect(!beforeOtherAnswer.contains { $0.hasPrefix("index") || $0.hasPrefix("submit") })
        #expect(full.filter { ["frame onDrop 1", "frame received 1", "frame retain 1"].contains($0) } == ["frame onDrop 1"])
        let acknowledged = try #require(full.firstIndex(of: "frame onDrop 1"))
        let recorded = try #require(full.firstIndex(of: "index gated_probe"))
        let submitted = try #require(full.firstIndex(of: "submit test.probe"))
        let answered = try #require(full.firstIndex(of: "frame line 1"))
        #expect(acknowledged < recorded)
        #expect(recorded < submitted)
        #expect(submitted < answered)
        await world.finish()
    }

    /// The modern `tools/call` of the gated probe.
    private static let call =
        #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"gated_probe","arguments":{"wait_seconds":0},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"rig","version":"1"}}}}"#

    /// A modern request of a method no server has, answered at once.
    private static let unknownMethod =
        #"{"jsonrpc":"2.0","id":2,"method":"no/such/method","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"rig","version":"1"}}}}"#

    /// Reads sent frames until the line answering request `id`; the connection records each one in the trace.
    private static func read(_ frames: inout AsyncStream<AgentFrame>.Iterator, untilAnswerTo id: Int) async {
        while let frame = await frames.next(isolation: #isolation) {
            if case .line(let bytes, _) = frame, RecordingConnection.answeredID(bytes) == String(id) {
                return
            }
        }
    }
}

/// A connection the test drives line by line, recording every frame the server sends in the trace as
/// `frame <kind> <line or request id>`.
private final class RecordingConnection: MCPConnection {
    /// Frames the server reads.
    let frames: AsyncStream<BridgeFrame>
    /// Producer of `frames`.
    private let input: AsyncStream<BridgeFrame>.Continuation
    /// Frames the server sent.
    let sent: AsyncStream<AgentFrame>
    /// Producer of `sent`.
    private let output: AsyncStream<AgentFrame>.Continuation
    /// The trace.
    private let trace: StepTrace

    /// A connection recording into `trace`.
    init(trace: StepTrace) {
        self.trace = trace
        (frames, input) = AsyncStream.makeStream(of: BridgeFrame.self)
        (sent, output) = AsyncStream.makeStream(of: AgentFrame.self)
    }

    /// The bridge sends a frame.
    func push(_ frame: BridgeFrame) {
        input.yield(frame)
    }

    /// The bridge sends line `seq` whole.
    func line(_ seq: UInt64, _ text: String) {
        input.yield(.lineChunk(seq: LineSequence(seq), bytes: Data(text.utf8)))
        input.yield(.lineEnd(seq: LineSequence(seq)))
    }

    /// The bridge goes away.
    func drop() {
        input.finish()
    }

    /// The approved test client.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        PeerMeasurement(principal: TestPrincipal(name: "approved"))
    }

    /// Records the frame, then hands it to the test.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        switch frame {
        case .onDrop(let seq, _): trace.record("frame onDrop \(seq.value)")
        case .received(let seq): trace.record("frame received \(seq.value)")
        case .retain(let seq, _, _): trace.record("frame retain \(seq.value)")
        case .line(let bytes, _): trace.record("frame line \(Self.answeredID(bytes) ?? "none")")
        case .lineChunk, .lineEnd, .release, .onGiveUp, .settled, .statFile, .readFile, .close: trace.record("frame other")
        }
        output.yield(frame)
    }

    /// Ends both directions.
    func close(_ reason: CloseReason) async {
        input.finish()
        output.finish()
    }

    /// The `id` of an answer line as JSON text, or `nil` for a line without one.
    static func answeredID(_ bytes: Data) -> String? {
        guard let document = try? JSONDocument.parse(Array(bytes)), let id = try? document.root[JSONKey("id")]?.value() else {
            return nil
        }
        return String(decoding: id.encoded(), as: UTF8.self)
    }
}

/// A gate the gated probe's plan waits at until the test opens it; the probe finds it through the task-local value
/// the test sets around the connection server.
private final class PlanGate: Sendable {
    /// The gate of the current connection.
    @TaskLocal static var current: PlanGate?

    /// Whether it is open, and the plans waiting.
    private let state = Mutex<GateState>(GateState())

    /// Returns once the gate is open.
    func passed() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = state.withLock { state -> Bool in
                guard !state.open else {
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if open {
                continuation.resume()
            }
        }
    }

    /// Opens the gate, releasing every waiting plan.
    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            defer { state.waiters = [] }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// The state of a `PlanGate`.
private struct GateState {
    /// Whether the gate is open.
    var open = false
    /// The plans waiting.
    var waiters: [CheckedContinuation<Void, Never>] = []
}

/// A command tool whose plan waits at the test's gate before it submits a probe.
private enum GatedProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "gated_probe"
    static let title: StaticString = "Gated Probe"
    static let description: ToolDescription = "Waits at the test's gate, then submits a probe, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// Waits at the gate, then submits a probe; without a gate it submits nothing, so the test fails rather than race.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        guard let gate = PlanGate.current else {
            throw .internalFault(FaultReference.logged("the gated probe ran without its gate"))
        }
        await gate.passed()
        return .submit(try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}
