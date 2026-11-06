import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// Step 11's path leg over the shipped relay (agent access 3.2 step 6, 7.7; AA-T10's file leg): the client's
/// `tools/call` goes through `RelayPump` to a `ConnectionServer` over the access server, whose production
/// `RelayFileTransfers` asks the pump's file code to stat and then read the path, chunk by chunk, into staging; a path
/// the bridge refuses answers `file_unreadable` with the bridge's reason. Nothing but the relay's `RelayFiles` is a
/// double.
@Suite(.scratchDirectory)
struct RelayTransferTests {
    /// The path the tests read.
    private static let path = "/Users/alice/Documents/a.bin"

    /// A server whose grant sends files without asking, with step 11 reading through the transfers `directory` lists.
    private static func server(_ world: CommandWorld, directory: BridgeTransferDirectory) throws -> AccessServer {
        let grant = AccessGrant(
            client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend,
            consentedClasses: Set(ActionClass.allCases), generation: 1, files: .sendWithoutAsking)
        world.steps.grants.grant(grant)
        return world.server(
            try AccessCatalog { UploadProbe.self }, standings: ["approved": AccessWorld.approved([grant])], facts: FixedFacts(accounts: [:], rooms: [:]),
            confirmations: world.confirmations, files: world.files.services(transfers: RelayFileTransfers(directory: directory)))
    }

    /// The modern `tools/call` line of an upload of `path`, request id 1.
    private static func call(_ path: String) -> Data {
        Data(
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"upload_probe","arguments":{"file":{"path":"\#(path)"},"take":true,"wait_seconds":0},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"rig","version":"1"}}}}"#
                + "\n").utf8)
    }

    /// A file of three relay chunks is stat-ed, then read whole through the pump's file worker, and staged with all of
    /// its bytes; the call is queued, the connection is delisted once the relay ends, and the directory notes the stat
    /// and the read with their sizes and none of the bytes (17.3's `bridgeTransfers`).
    @Test func pathIsStatedAndReadThroughTheRelay() async throws {
        // Arrange
        let world = CommandWorld()
        let directory = BridgeTransferDirectory()
        let server = try Self.server(world, directory: directory)
        let files = MemoryRelayFiles()
        files.put(Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0) }), at: Self.path)
        let rig = RelayRig(handler: server, directory: directory, files: files)

        // Act
        let answer = try await rig.run { rig in
            rig.terminal.type(Self.call(Self.path))
            return try await rig.terminal.answer(to: 1)
        }

        // Assert
        let result = try #require(answer["result"])
        #expect(try result["structuredContent"]?["state"]?.string() == "queued")
        #expect(files.calls == ["stat \(Self.path)", "open \(Self.path)", "chunk 262144", "chunk 262144", "chunk 75712", "end 600000"])
        let staged = world.files.staging.stagedFiles(of: AccessWorld.aliceKey)
        #expect(staged.count == 1)
        #expect(try staged.first?.resourceValues(forKeys: [.fileSizeKey]).fileSize == 600_000)
        #expect(world.files.quota.charges == [600_000])
        #expect(directory.connectionCount == 0)
        #expect(
            directory.records == [
                BridgeTransferRecord(connection: 1, path: Self.path, transfer: .stat(.bytes(600_000))),
                BridgeTransferRecord(connection: 1, path: Self.path, transfer: .read(.bytes(600_000))),
            ])
        await world.finish()
    }

    /// A path the bridge finds nothing at answers `file_unreadable` with the reason `notFound`, after the stat alone:
    /// nothing is read, charged or submitted, and the directory notes the refused stat.
    @Test func pathTheBridgeRefusesIsUnreadable() async throws {
        // Arrange
        let world = CommandWorld()
        let directory = BridgeTransferDirectory()
        let server = try Self.server(world, directory: directory)
        let files = MemoryRelayFiles()
        let rig = RelayRig(handler: server, directory: directory, files: files)

        // Act
        let answer = try await rig.run { rig in
            rig.terminal.type(Self.call(Self.path))
            return try await rig.terminal.answer(to: 1)
        }

        // Assert
        let error = try #require(answer["result"]?["_meta"]?["app.fabric/error"])
        #expect(try error["code"]?.string() == "file_unreadable")
        #expect(try error["reason"]?.string() == "notFound")
        #expect(files.calls == ["stat \(Self.path)"])
        #expect(directory.records == [BridgeTransferRecord(connection: 1, path: Self.path, transfer: .stat(.refused(.notFound)))])
        #expect(world.files.quota.charges.isEmpty)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }
}

/// The shipped relay pump over a test terminal and in-memory files, joined to a connection server by an in-process
/// pipe in place of the Mach service.
private final class RelayRig: Sendable {
    /// The client's stdio.
    let terminal = PipeTerminal()
    /// The pipe between the pump and the connection server.
    private let pipe = FramePipe()
    /// The relay.
    private let pump: RelayPump
    /// The agent's side of the connection.
    private let server: ConnectionServer

    /// A rig serving `handler`, whose connection lists its transfers in `directory`, with the bridge reading `files`.
    init(handler: AccessServer, directory: BridgeTransferDirectory, files: MemoryRelayFiles) {
        pump = RelayPump(
            upstream: BridgeEnd(pipe: pipe), terminal: terminal, files: files, clock: StillClock(), limits: .standard, mode: .standard, parent: 1,
            relay: RelayIdentity.random())
        server = ConnectionServer(connection: AgentEnd(pipe: pipe), handler: handler, limits: .standard, number: 1, transfers: directory) { _ in .serve }
    }

    /// Runs the pump and the connection while `body` drives the terminal, then ends stdin and waits for both to stop.
    func run<Result: Sendable>(_ body: (RelayRig) async throws -> Result) async throws -> Result {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await self.server.run() }
            group.addTask { _ = await self.pump.run() }
            let result: Result
            do {
                result = try await body(self)
            } catch {
                terminal.endInput()
                try await group.waitForAll()
                throw error
            }
            terminal.endInput()
            try await group.waitForAll()
            return result
        }
    }
}

/// The two directions between the pump and the connection server.
private final class FramePipe: Sendable {
    /// Frames the bridge sends the agent.
    let toAgent = AsyncStream.makeStream(of: BridgeFrame.self)
    /// Frames the agent sends the bridge.
    let toBridge = AsyncStream.makeStream(of: AgentFrame.self)
    /// Whether the bridge's one session was handed out.
    let connected = Mutex(false)

    /// Ends both directions.
    func close() {
        toAgent.continuation.finish()
        toBridge.continuation.finish()
    }
}

/// The bridge's end: the upstream gives the one session, which carries the pump's frames to the agent.
private struct BridgeEnd: RelayUpstream, RelaySession {
    /// The pipe.
    let pipe: FramePipe

    /// The session, once; a second lookup finds no agent.
    func connect() async throws(RelayConnectFailure) -> any RelaySession {
        guard pipe.connected.withLock({ connected in
            defer { connected = true }
            return !connected
        }) else {
            throw .unavailable
        }
        return self
    }

    /// The agent's frames.
    var frames: AsyncStream<AgentFrame> {
        pipe.toBridge.stream
    }

    /// Hands a frame to the agent.
    func send(_ frame: BridgeFrame) {
        pipe.toAgent.continuation.yield(frame)
    }

    /// The pipe holds nothing back.
    func drained() async {}

    /// Ends the session.
    func close() {
        pipe.close()
    }
}

/// The agent's end: the approved test client's connection.
private struct AgentEnd: MCPConnection {
    /// The pipe.
    let pipe: FramePipe

    /// The bridge's frames.
    var frames: AsyncStream<BridgeFrame> {
        pipe.toAgent.stream
    }

    /// The approved test client.
    func peer(for hello: BridgeHello) async -> PeerMeasurement {
        PeerMeasurement(principal: TestPrincipal(name: "approved"))
    }

    /// Hands a frame to the bridge; throws once the pipe closed.
    func send(_ frame: AgentFrame) async throws(ConnectionClosed) {
        guard case .enqueued = pipe.toBridge.continuation.yield(frame) else {
            throw ConnectionClosed()
        }
    }

    /// Ends both directions.
    func close(_ reason: CloseReason) async {
        pipe.close()
    }
}

/// The client's stdio: stdin the test types, stdout cut into lines the test reads.
private final class PipeTerminal: RelayTerminal {
    /// Stdin.
    private let input = TrackedStream<Data>.makeStream()
    /// Complete stdout lines.
    private let lines = TrackedStream<Data>.makeStream()
    /// Stdout bytes after the last newline.
    private let partial = Mutex(Data())

    /// The client writes `bytes` to the relay's stdin.
    func type(_ bytes: Data) {
        input.continuation.yield(bytes)
    }

    /// The client closes stdin.
    func endInput() {
        input.continuation.finish()
    }

    /// The next bytes typed; `nil` once stdin ended.
    func read(maximum: Int) async -> Data? {
        var reader = input.stream.makeAsyncIterator()
        return await reader.next()
    }

    /// Cuts stdout into lines.
    func writeOutput(_ bytes: Data) {
        let complete = partial.withLock { partial -> [Data] in
            partial.append(bytes)
            var complete: [Data] = []
            while let newline = partial.firstIndex(of: 0x0A) {
                complete.append(Data(partial[partial.startIndex..<newline]))
                partial = Data(partial[partial.index(after: newline)...])
            }
            return complete
        }
        for line in complete {
            lines.continuation.yield(line)
        }
    }

    /// The relay's fixed lines are not read.
    func writeNotice(_ notice: BridgeNotice) {}

    /// The first stdout line answering request `id`.
    func answer(to id: Int) async throws -> JSONView {
        for await line in lines.stream {
            let root = try JSONDocument.parse(Array(line)).root
            if let answered = try root["id"]?.value(), String(decoding: answered.encoded(), as: UTF8.self) == String(id) {
                return root
            }
        }
        throw RigFailure.noAnswer
    }
}

/// Why the rig gave up.
private enum RigFailure: Error {
    /// Stdout ended without the answer.
    case noAnswer
}

/// The relay's clock, standing still: a sleep returns only when its task is cancelled, so the lookup's window never
/// ends and no reconnect pause passes.
private struct StillClock: RelayClock {
    /// Always the origin.
    func now() -> Duration {
        .zero
    }

    /// Waits until cancelled.
    func sleep(for duration: Duration) async throws(CancellationError) {
        await CancelWait().wait()
        throw CancellationError()
    }

    /// Returns at once for a deadline reached, otherwise waits until cancelled.
    func sleep(until deadline: Duration) async throws(CancellationError) {
        guard deadline > .zero else {
            return
        }
        await CancelWait().wait()
        throw CancellationError()
    }
}

/// A wait that ends only with its task's cancellation.
private final class CancelWait: Sendable {
    /// The parked caller, or the cancellation that came first.
    private let state = Mutex(CancelWaitState.waiting(nil))

    /// Returns once the calling task is cancelled.
    func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let cancelled = state.withLock { state -> Bool in
                    guard case .waiting = state else {
                        return true
                    }
                    state = .waiting(continuation)
                    return false
                }
                if cancelled {
                    continuation.resume()
                }
            }
        } onCancel: {
            let parked = state.withLock { state -> CheckedContinuation<Void, Never>? in
                defer { state = .cancelled }
                guard case .waiting(let continuation) = state else {
                    return nil
                }
                return continuation
            }
            parked?.resume()
        }
    }
}

/// Where a `CancelWait` is.
private enum CancelWaitState {
    /// Waiting, with the caller once it parked.
    case waiting(CheckedContinuation<Void, Never>?)
    /// The task was cancelled.
    case cancelled
}

/// The bridge's file access over files in memory, each with a fixed identity, recording every stat, open and chunk.
private final class MemoryRelayFiles: RelayFiles {
    /// The files by path.
    private let files = Mutex<[String: Data]>([:])
    /// The calls, in order.
    private let log = Mutex<[String]>([])

    /// Puts `bytes` at `path`.
    func put(_ bytes: Data, at path: String) {
        files.withLock { $0[path] = bytes }
    }

    /// The calls so far.
    var calls: [String] {
        log.withLock { $0 }
    }

    /// Records `call`.
    func record(_ call: String) {
        log.withLock { $0.append(call) }
    }

    /// The identity of the file at `path`.
    func stat(_ path: String) -> FileStatAnswer {
        record("stat \(path)")
        guard let bytes = files.withLock({ $0[path] }) else {
            return .refused(.notFound)
        }
        return .found(Self.identity(path, size: bytes.count))
    }

    /// A reader over the file, refused unless it still has `expected`'s identity and fits `maxBytes`.
    func open(_ path: String, expected: FileStat, maxBytes: Int64) -> FileOpening {
        record("open \(path)")
        guard let bytes = files.withLock({ $0[path] }), Self.identity(path, size: bytes.count) == expected else {
            return .refused(.changed)
        }
        guard Int64(bytes.count) <= maxBytes else {
            return .refused(.tooLarge)
        }
        return .opened(MemoryRelayReader(content: bytes, files: self))
    }

    /// The fixed identity of a file of `size` bytes at `path`.
    private static func identity(_ path: String, size: Int) -> FileStat {
        FileStat(resolvedPath: path, device: 9, inode: 42, size: Int64(size), modifiedSeconds: 1_700_000_000, modifiedNanoseconds: 0)
    }
}

/// Reads bytes in memory a chunk per call, recording each.
private final class MemoryRelayReader: RelayFileReader {
    /// The bytes.
    private let content: Data
    /// Where calls are recorded.
    private let files: MemoryRelayFiles
    /// Bytes given so far.
    private let offset = Mutex(0)

    /// A reader over `content` recording into `files`.
    init(content: Data, files: MemoryRelayFiles) {
        self.content = content
        self.files = files
    }

    /// The next chunk, or the end.
    func next(chunkBytes: Int) -> FileReadPart {
        let range = offset.withLock { offset -> Range<Int> in
            let start = offset
            offset = min(content.count, start + chunkBytes)
            return start..<offset
        }
        guard !range.isEmpty else {
            files.record("end \(content.count)")
            return .end(size: Int64(content.count))
        }
        files.record("chunk \(range.count)")
        return .chunk(content.subdata(in: range))
    }

    /// Nothing to close.
    func close() {}
}
