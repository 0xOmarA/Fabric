import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The principal every test connection carries.
struct TestPrincipal: PeerPrincipal {
    /// Which client the test plays.
    let name: String
}

/// A connection the test drives frame by frame.
final class FakeConnection: MCPConnection, Sendable {
    /// Frames the server reads.
    let frames: AsyncStream<BridgeFrame>
    /// Producer of `frames`.
    private let input: AsyncStream<BridgeFrame>.Continuation
    /// Frames the server sent.
    let sent: AsyncStream<AgentFrame>
    /// Producer of `sent`.
    private let output: AsyncStream<AgentFrame>.Continuation
    /// The reason the server closed with, if it did.
    private let closedWith = Mutex<CloseReason?>(nil)
    /// Every hello the server measured, in order.
    private let measuredHellos = Mutex<[BridgeHello]>([])

    /// A fresh connection.
    init() {
        (frames, input) = AsyncStream.makeStream(of: BridgeFrame.self)
        (sent, output) = AsyncStream.makeStream(of: AgentFrame.self)
    }

    /// The test bridge sends a frame.
    func push(_ frame: BridgeFrame) {
        input.yield(frame)
    }

    /// The bridge goes away.
    func drop() {
        input.finish()
    }

    /// The test principal; the hello is recorded.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        measuredHellos.withLock { $0.append(hello) }
        return PeerMeasurement(principal: TestPrincipal(name: "test"))
    }

    /// The hellos the server measured.
    var measured: [BridgeHello] {
        measuredHellos.withLock { $0 }
    }

    /// Records a sent frame.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        output.yield(frame)
    }

    /// Records the close and ends both directions.
    func close(_ reason: CloseReason) async {
        closedWith.withLock { $0 = reason }
        input.finish()
        output.finish()
    }

    /// The close reason, if any.
    var closeReason: CloseReason? {
        closedWith.withLock { $0 }
    }
}

/// A recorded call the fake handler received.
struct RecordedCall: Sendable {
    /// The tool name.
    let name: String
    /// The era of the request.
    let era: MCPEra
    /// The keys of the input responses passed in.
    let responseKeys: [String]
    /// The `action` of each input response, by key.
    let actions: [String: String]
    /// The echoed state.
    let state: String?
    /// The declared elicitation modes.
    let modes: Set<ElicitationMode>
}

/// A handler whose answers the test sets.
final class FakeHandler: MCPHandler, Sendable {
    /// What `tools/call` answers.
    private let call: @Sendable (ToolCall) async -> CallOutcome
    /// The listed tools.
    private let tools: [ToolDescriptor]
    /// Every call received.
    private let calls = Mutex<[RecordedCall]>([])
    /// Feeds handed out, in order.
    private let feeds = Mutex<[TrackedStream<ServerChange>.Continuation]>([])
    /// Interests asked for, in order.
    private let interests = Mutex<[ChangeInterest]>([])
    /// The number of interests asked for, which a test waits on instead of polling.
    private let interestCount = CountWaiters()
    /// What `describe` waits on before it answers, if anything, so a test can order an `initialize` answer after
    /// others.
    private let describeHold: DescribeHold?

    /// A handler.
    init(
        tools: [ToolDescriptor] = FakeHandler.sampleTools, describeHold: DescribeHold? = nil,
        call: @escaping @Sendable (ToolCall) async -> CallOutcome = FakeHandler.echo
    ) {
        self.tools = tools
        self.describeHold = describeHold
        self.call = call
    }

    /// Three sample tools.
    static let sampleTools: [ToolDescriptor] = ["zeta", "alpha", "mid"].map { name in
        ToolDescriptor(
            name: name, title: name, description: "A sample tool.",
            inputSchema: ["type": "object", "additionalProperties": false], outputSchema: nil, annotations: ["readOnlyHint": true])
    }

    /// Answers every call with one text block.
    static let echo: @Sendable (ToolCall) async -> CallOutcome = { call in
        .complete(ToolResultBody(content: [.text("ok:" + call.name)], structured: ["ok": true], status: .success, meta: [:]))
    }

    /// Constant server info, once the hold lets the call through.
    func describe(for peer: PeerContext) async -> ServerDescription {
        await describeHold?.pass()
        return ServerDescription(
            info: ServerInfo(name: "fabric", title: "Fabric", version: "1.0"), instructions: "Test instructions.",
            icon: ServerIcon(dataURI: "data:image/png;base64,AAAA", sizes: "64x64"))
    }

    /// The tools in order.
    func listTools(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ToolListing {
        guard page.cursor == nil else {
            throw MCPFault(code: .invalidParams, message: "Invalid cursor.")
        }
        return ToolListing(tools: tools, next: nil)
    }

    /// Records and answers a call.
    func callTool(_ call: ToolCall, for peer: PeerContext) async -> CallOutcome {
        var actions: [String: String] = [:]
        for (key, view) in call.inputResponses {
            actions[key] = (try? view["action"]?.string()) ?? "?"
        }
        calls.withLock {
            $0.append(
                RecordedCall(
                    name: call.name, era: call.peer.era, responseKeys: call.inputResponses.keys.sorted(), actions: actions,
                    state: call.requestState, modes: call.peer.capabilities.elicitation))
        }
        return await self.call(call)
    }

    /// One resource.
    func listResources(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceListing {
        ResourceListing(resources: [["uri": "fabric://accounts", "name": "accounts"]], next: nil)
    }

    /// One template.
    func listResourceTemplates(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceTemplateListing {
        ResourceTemplateListing(templates: [["uriTemplate": "fabric://n/{n}", "name": "n"]], next: nil)
    }

    /// Known: `fabric://accounts`; everything else is not found.
    func readResource(_ read: ResourceReadRequest, for peer: PeerContext) async -> ReadOutcome {
        guard read.uri == "fabric://accounts" else {
            return .notFound
        }
        return .contents([["uri": "fabric://accounts", "mimeType": "application/json", "text": "[]"]], lifetime: .list)
    }

    /// No prompts.
    func listPrompts(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> PromptListing {
        PromptListing(prompts: [], next: nil)
    }

    /// Every prompt is unknown.
    func getPrompt(_ get: PromptGetRequest, for peer: PeerContext) async throws(MCPFault) -> PromptResult {
        throw MCPFault(code: .invalidParams, message: "Unknown prompt.")
    }

    /// A feed the test pushes into.
    func changes(for peer: PeerContext, interest: ChangeInterest) async -> TrackedStream<ServerChange> {
        let feed = TrackedStream<ServerChange>.makeStream()
        feeds.withLock { $0.append(feed.continuation) }
        interests.withLock { $0.append(interest) }
        interestCount.increment()
        return feed.stream
    }

    /// Returns once `count` interests have been asked for, and with them their feeds handed out.
    func untilInterests(_ count: Int) async {
        _ = await interestCount.wait(atLeast: count)
    }

    /// Pushes a change into every feed handed out.
    func announce(_ change: ServerChange) {
        for feed in feeds.withLock({ $0 }) {
            feed.yield(change)
        }
    }

    /// Calls received so far.
    var recordedCalls: [RecordedCall] {
        calls.withLock { $0 }
    }

    /// Interests asked for so far.
    var recordedInterests: [ChangeInterest] {
        interests.withLock { $0 }
    }
}

/// Lets the first `passing` `describe` calls through and holds every later one until `release()`, so a test decides
/// when an answer built from `describe` (such as `initialize`'s) can come out, instead of leaving it to scheduling.
final class DescribeHold: Sendable {
    /// Where the hold is.
    private enum Phase {
        /// Calls still pass freely; the count is how many more may.
        case passing(Int)
        /// Calls wait; these are waiting.
        case holding([CheckedContinuation<Void, Never>])
        /// Released: every call passes.
        case released
    }

    /// The current phase.
    private let phase: Mutex<Phase>

    /// A hold that lets `passing` calls through before it engages.
    init(passing: Int) {
        phase = Mutex(passing > 0 ? .passing(passing) : .holding([]))
    }

    /// Returns at once while calls pass, otherwise once `release()` is called.
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let passes = phase.withLock { phase -> Bool in
                switch phase {
                case .passing(let remaining):
                    phase = remaining > 1 ? .passing(remaining - 1) : .holding([])
                    return true
                case .holding(let waiting):
                    phase = .holding(waiting + [continuation])
                    return false
                case .released:
                    return true
                }
            }
            if passes {
                continuation.resume()
            }
        }
    }

    /// Lets every held call and every later one through.
    func release() {
        let waiting = phase.withLock { phase -> [CheckedContinuation<Void, Never>] in
            defer { phase = .released }
            if case .holding(let waiting) = phase {
                return waiting
            }
            return []
        }
        for continuation in waiting {
            continuation.resume()
        }
    }
}

/// One answer line the server wrote, with the frames that came before it.
struct ServerLine: Sendable {
    /// The line's bytes.
    let bytes: [UInt8]
    /// The request it settled, if any.
    let settles: LineSequence?

    /// The parsed line.
    var json: JSONView {
        get throws {
            try JSONDocument.parse(bytes).root
        }
    }

    /// The line as text.
    var text: String {
        String(decoding: bytes, as: UTF8.self)
    }
}

/// A test bridge talking to a `ConnectionServer` over a fake connection, used by one test task.
final class RigClient {
    /// The connection.
    let connection = FakeConnection()
    /// The handler.
    let handler: FakeHandler
    /// The server.
    let server: ConnectionServer
    /// The next line number.
    private var nextSeq: UInt64 = 1
    /// Frames received so far.
    private(set) var frames: [AgentFrame] = []
    /// The partial line being reassembled.
    private var partial: [UInt8] = []
    /// The iterator over sent frames.
    private var reader: AsyncStream<AgentFrame>.Iterator

    /// A client over a fresh server, which lists its file transfers in `transfers`.
    init(
        handler: FakeHandler = FakeHandler(), limits: MCPLimits = .standard, mode: RelayMode = .standard,
        transfers: BridgeTransferDirectory = BridgeTransferDirectory()
    ) {
        self.handler = handler
        server = ConnectionServer(connection: connection, handler: handler, limits: limits, number: 1, transfers: transfers) { _ in .serve }
        reader = connection.sent.makeAsyncIterator()
        connection.push(.hello(BridgeHello(mode: mode, parent: 1234, relay: rigRelay, resumed: false)))
    }

    /// Sends one line; answers its number.
    @discardableResult
    func send(_ text: String) -> LineSequence {
        send(bytes: Array(text.utf8))
    }

    /// Sends one line of raw bytes in chunks; answers its number.
    @discardableResult
    func send(bytes: [UInt8]) -> LineSequence {
        let seq = takeSeq()
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + 256 * 1024)
            connection.push(.lineChunk(seq: seq, bytes: Data(bytes[offset..<end])))
            offset = end
        }
        connection.push(.lineEnd(seq: seq))
        return seq
    }

    /// Sends the abandonment of an over-long line, as the bridge does.
    @discardableResult
    func sendAbandoned() -> LineSequence {
        let seq = takeSeq()
        connection.push(.lineChunk(seq: seq, bytes: Data(repeating: 0x20, count: 16)))
        connection.push(.lineAbandoned(seq: seq))
        return seq
    }

    /// Sends a replay of a retained line.
    func replay(_ seq: LineSequence, _ text: String, note: RelayNote?) {
        connection.push(.replay(seq: seq, bytes: Data(text.utf8), note: note))
    }

    /// Takes the next line number.
    private func takeSeq() -> LineSequence {
        defer { nextSeq += 1 }
        return LineSequence(nextSeq)
    }

    /// The next line the server wrote; `nil` once the connection ended.
    func nextLine() async -> ServerLine? {
        while let frame = await reader.next(isolation: #isolation) {
            frames.append(frame)
            switch frame {
            case .line(let bytes, let settles):
                return ServerLine(bytes: Array(bytes), settles: settles)
            case .lineChunk(let bytes):
                partial += bytes
            case .lineEnd(let settles):
                defer { partial = [] }
                return ServerLine(bytes: partial, settles: settles)
            case .received, .retain, .release, .onDrop, .onGiveUp, .settled, .statFile, .readFile, .close:
                continue
            }
        }
        return nil
    }

    /// The next frame the server sent, whatever it is; `nil` once the connection ended.
    func nextFrame() async -> AgentFrame? {
        guard let frame = await reader.next(isolation: #isolation) else {
            return nil
        }
        frames.append(frame)
        return frame
    }

    /// Lines until one satisfies `stop` (included).
    func lines(until stop: (ServerLine) throws -> Bool) async rethrows -> [ServerLine] {
        var lines: [ServerLine] = []
        while let line = await nextLine() {
            lines.append(line)
            if try stop(line) {
                break
            }
        }
        return lines
    }

    /// Ends the connection.
    func drop() {
        connection.drop()
    }
}

/// The relay identity of every rig connection.
let rigRelay = RelayIdentity.random()

/// A modern request line.
func modern(_ id: String, _ method: String, _ params: String = "", capabilities: String = "{}") -> String {
    let separator = params.isEmpty ? "" : ","
    return #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{\#(params)\#(separator)"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":\#(capabilities),"io.modelcontextprotocol/clientInfo":{"name":"rig","version":"1"}}}}"#
}

/// A legacy request line.
func legacy(_ id: String, _ method: String, _ params: String = "{}") -> String {
    #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#
}

/// A legacy `initialize` at `revision`.
func initialize(_ id: String, revision: String, capabilities: String = "{}") -> String {
    legacy(id, "initialize", #"{"protocolVersion":"\#(revision)","capabilities":\#(capabilities),"clientInfo":{"name":"rig","version":"1"}}"#)
}

/// The members of an object view, in order.
func keys(_ view: JSONView?) -> [String] {
    ((try? view?.members()) ?? []).map(\.key.rawValue)
}

/// Runs `body` with a server serving the client, ending the connection after.
func withServer<Result: Sendable>(_ client: RigClient, _ body: (RigClient) async throws -> Result) async rethrows -> Result {
    let server = client.server
    return try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { await server.run() }
        let result = try await body(client)
        client.drop()
        try await group.waitForAll()
        return result
    }
}
