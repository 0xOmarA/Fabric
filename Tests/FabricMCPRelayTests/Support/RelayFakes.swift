import FabricMCPRelay
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The parent of every relay suite.
@Suite(.scratchDirectory, .timeLimit(.minutes(1))) struct FabricMCPRelaySuite {}

/// A session the test drives: it pushes the agent's frames and reads what the pump sent.
final class FakeSession: RelaySession, Sendable {
    /// The agent's frames as the pump reads them.
    let frames: AsyncStream<AgentFrame>
    /// Producer of `frames`.
    private let agent: AsyncStream<AgentFrame>.Continuation
    /// What the pump sent, in order.
    let sent: AsyncStream<BridgeFrame>
    /// Producer of `sent`.
    private let sentQueue: AsyncStream<BridgeFrame>.Continuation
    /// Every frame sent so far, for assertions after the fact.
    private let log = Mutex<[BridgeFrame]>([])
    /// Whether the pump closed the session.
    private let closedFlag = Mutex(false)

    /// A fresh session.
    init() {
        (frames, agent) = AsyncStream.makeStream(of: AgentFrame.self)
        (sent, sentQueue) = AsyncStream.makeStream(of: BridgeFrame.self)
    }

    /// Records a frame the pump sent.
    func send(_ frame: BridgeFrame) {
        log.withLock { $0.append(frame) }
        sentQueue.yield(frame)
    }

    /// The pump closed the session.
    func close() {
        closedFlag.withLock { $0 = true }
        agent.finish()
        sentQueue.finish()
    }

    /// The agent sends a frame.
    func push(_ frame: AgentFrame) {
        agent.yield(frame)
    }

    /// The session drops (the agent died).
    func drop() {
        agent.finish()
        sentQueue.finish()
    }

    /// Every frame the pump sent so far.
    var sentFrames: [BridgeFrame] {
        log.withLock { $0 }
    }

    /// Whether the pump closed this session.
    var wasClosed: Bool {
        closedFlag.withLock { $0 }
    }
}

/// Reads `count` frames from a session's `sent` stream.
func nextSent(_ iterator: inout AsyncStream<BridgeFrame>.Iterator, count: Int) async -> [BridgeFrame] {
    var frames: [BridgeFrame] = []
    while frames.count < count, let frame = await iterator.next(isolation: #isolation) {
        frames.append(frame)
    }
    return frames
}

/// Reads frames until one satisfies `stop`, which is included.
func sentUntil(_ iterator: inout AsyncStream<BridgeFrame>.Iterator, _ stop: (BridgeFrame) -> Bool) async -> [BridgeFrame] {
    var frames: [BridgeFrame] = []
    while let frame = await iterator.next(isolation: #isolation) {
        frames.append(frame)
        if stop(frame) {
            break
        }
    }
    return frames
}

/// One answer of the scripted upstream.
enum ConnectStep: Sendable {
    /// Connects to this session.
    case session(FakeSession)
    /// No agent answers.
    case unavailable
    /// The agent fails the requirement.
    case unverified
    /// Waits until the test opens the gate, then takes the next step.
    case wait(Gate)
}

/// An upstream that answers lookups from a script; once the script is used up, every lookup is unavailable.
final class ScriptedUpstream: RelayUpstream, Sendable {
    /// The remaining steps.
    private let steps: Mutex<[ConnectStep]>
    /// Lookups made so far.
    private let attempts = Mutex(0)

    /// An upstream following `steps`.
    init(_ steps: [ConnectStep]) {
        self.steps = Mutex(steps)
    }

    /// Takes the next step of the script.
    func connect() async throws(RelayConnectFailure) -> any RelaySession {
        while true {
            attempts.withLock { $0 += 1 }
            let step = steps.withLock { $0.isEmpty ? ConnectStep.unavailable : $0.removeFirst() }
            switch step {
            case .session(let session): return session
            case .unavailable: throw .unavailable
            case .unverified: throw .unverified
            case .wait(let gate): await gate.passed()
            }
        }
    }

    /// How many lookups the pump made.
    var lookups: Int {
        attempts.withLock { $0 }
    }
}

/// A one-shot gate a test opens.
final class Gate: Sendable {
    /// Signals the opening.
    private let stream: AsyncStream<Void>
    /// Producer of `stream`.
    private let opener: AsyncStream<Void>.Continuation

    /// A closed gate.
    init() {
        (stream, opener) = AsyncStream.makeStream(of: Void.self)
    }

    /// Opens the gate.
    func open() {
        opener.yield()
        opener.finish()
    }

    /// Waits until the gate opens.
    func passed() async {
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next(isolation: #isolation)
    }
}

/// What the pump wrote to the client.
enum TerminalEvent: Sendable, Equatable {
    /// Bytes on stdout.
    case output(Data)
    /// A fixed line on stderr.
    case notice(BridgeNotice)
}

/// Stdin the test feeds and stdout and stderr it reads.
final class FakeTerminal: RelayTerminal, Sendable {
    /// What stdin delivers.
    private let input: AsyncStream<Data>
    /// Producer of `input`.
    private let stdin: AsyncStream<Data>.Continuation
    /// Everything written, in order.
    private let written = Mutex<[TerminalEvent]>([])
    /// Writes as they happen.
    let events: AsyncStream<TerminalEvent>
    /// Producer of `events`.
    private let eventQueue: AsyncStream<TerminalEvent>.Continuation

    /// A terminal with nothing typed yet.
    init() {
        (input, stdin) = AsyncStream.makeStream(of: Data.self)
        (events, eventQueue) = AsyncStream.makeStream(of: TerminalEvent.self)
    }

    /// The client writes bytes to the bridge's stdin.
    func type(_ bytes: Data) {
        stdin.yield(bytes)
    }

    /// The client closes stdin.
    func endInput() {
        stdin.finish()
    }

    /// The next stdin bytes.
    func read(maximum: Int) async -> Data? {
        var iterator = input.makeAsyncIterator()
        return await iterator.next(isolation: #isolation)
    }

    /// Records stdout bytes.
    func writeOutput(_ bytes: Data) {
        written.withLock { $0.append(.output(bytes)) }
        eventQueue.yield(.output(bytes))
    }

    /// Records a stderr line.
    func writeNotice(_ notice: BridgeNotice) {
        written.withLock { $0.append(.notice(notice)) }
        eventQueue.yield(.notice(notice))
    }

    /// Everything on stdout so far.
    var output: Data {
        written.withLock { events in
            events.reduce(into: Data()) { total, event in
                if case .output(let bytes) = event {
                    total.append(bytes)
                }
            }
        }
    }

    /// Every stderr line so far.
    var notices: [BridgeNotice] {
        written.withLock { events in
            events.compactMap { event in
                if case .notice(let notice) = event { notice } else { nil }
            }
        }
    }
}

/// Waits until stdout holds at least `count` bytes.
func outputReaches(_ terminal: FakeTerminal, _ iterator: inout AsyncStream<TerminalEvent>.Iterator, count: Int) async {
    while terminal.output.count < count, await iterator.next(isolation: #isolation) != nil {}
}

/// A clock whose sleeps pass at once in virtual time, so the 30-second window needs no waiting.
final class VirtualClock: RelayClock, Sendable {
    /// Virtual time so far.
    private let elapsed = Mutex(Duration.zero)

    /// A clock at its origin.
    init() {}

    /// Virtual time.
    func now() -> Duration {
        elapsed.withLock { $0 }
    }

    /// Advances virtual time and yields once.
    func sleep(for duration: Duration) async throws(CancellationError) {
        elapsed.withLock { $0 += duration }
        await Task.yield()
        if Task.isCancelled {
            throw CancellationError()
        }
    }
}

/// File access that finds nothing, for pumps that transfer no files.
struct NoFiles: RelayFiles {
    /// Nothing is found.
    func stat(_ path: String) -> FileStatAnswer {
        .refused(.notFound)
    }

    /// Every read is refused.
    func read(_ path: String, expected: FileStat, maxBytes: Int64, chunkBytes: Int) -> AsyncStream<FileReadPart> {
        AsyncStream { continuation in
            continuation.yield(.refused(.notFound))
            continuation.finish()
        }
    }
}

/// The relay identity every test pump uses.
let testRelay = RelayIdentity.random()

/// A pump over fakes with the given bounds.
func makePump(
    _ upstream: ScriptedUpstream, _ terminal: FakeTerminal, limits: RelayLimits = .standard, files: any RelayFiles = NoFiles()
) -> RelayPump {
    RelayPump(
        upstream: upstream, terminal: terminal, files: files, clock: VirtualClock(), limits: limits, mode: .standard,
        parent: 4242, relay: testRelay)
}

/// Bytes of a string.
func bytes(_ text: String) -> Data {
    Data(text.utf8)
}

/// The lines a session received, reassembled from chunks and ends (abandoned lines excluded).
func reassembledLines(_ frames: [BridgeFrame]) -> [LineSequence: Data] {
    var partial: [LineSequence: Data] = [:]
    var lines: [LineSequence: Data] = [:]
    for frame in frames {
        switch frame {
        case .lineChunk(let seq, let bytes): partial[seq, default: Data()].append(bytes)
        case .lineEnd(let seq): lines[seq] = partial.removeValue(forKey: seq) ?? Data()
        case .lineAbandoned(let seq): partial[seq] = nil
        case .hello, .replay, .fileStat, .fileChunk, .fileEnd, .fileRefused: break
        }
    }
    return lines
}
