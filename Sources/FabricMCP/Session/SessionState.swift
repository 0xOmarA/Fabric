import FabricJSON
import FabricMCPRelay
import Foundation

/// The legacy session an `initialize` created on a connection (agent access 3.6).
struct LegacySession: Sendable {
    /// The negotiated revision.
    let revision: ProtocolRevision
    /// What `initialize` declared.
    let peer: RequestPeer
    /// The line that carried `initialize` (retained).
    let line: LineSequence
    /// Subscribed URIs by the line of their `resources/subscribe` (retained).
    var subscriptions: [String: LineSequence] = [:]
    /// Stops the session's change feed.
    let stop: CancelSignal
}

/// One open listen stream.
struct ListenStream: Sendable {
    /// The line of the listen request (retained).
    let line: LineSequence
    /// What it asked for and what was honoured.
    let interest: ChangeInterest
    /// Stops the stream.
    let stop: CancelSignal
}

/// One request in flight.
struct InFlight: Sendable {
    /// The line that carried it.
    let line: LineSequence
    /// Cancels it.
    let stop: CancelSignal
}

/// A one-shot signal that ends a piece of connection work: a request the client cancelled, a stream torn down.
struct CancelSignal: Sendable {
    /// Fires once.
    let stream: AsyncStream<Void>
    /// Producer of `stream`.
    private let continuation: AsyncStream<Void>.Continuation

    /// A signal not yet fired.
    init() {
        (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    }

    /// Fires the signal.
    func fire() {
        continuation.yield()
        continuation.finish()
    }

    /// Runs `body`, cancelling it when the signal fires first; `nil` when it was cancelled.
    func race<Result: Sendable>(_ body: @escaping @Sendable () async -> Result) async -> Result? {
        await withTaskGroup(of: Result?.self) { group in
            group.addTask { await body() }
            group.addTask { [stream] in
                for await _ in stream {
                    break
                }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// What the writer sends, in order.
enum Outbound: Sendable {
    /// A control frame (acknowledgements, retains, drop answers).
    case frame(AgentFrame)
    /// One outbound line, settling the request it answers.
    case line([UInt8], settles: LineSequence?)
}

/// A line being assembled from chunks.
struct PendingLine: Sendable {
    /// Its number.
    let seq: LineSequence
    /// Its bytes so far.
    var bytes: [UInt8]
    /// Whether it passed the inbound bound here (the bridge abandons first; this is the agent's own check).
    var overLong: Bool
}

/// The legacy elicitations Fabric sent and waits for.
struct PendingElicitation: Sendable {
    /// The `tools/call` it belongs to.
    let request: RPCID
    /// Resumed with the client's answer, or a cancel.
    let answer: CheckedContinuation<ElicitationAnswer, Never>
}

/// The client's answer to one `elicitation/create`.
enum ElicitationAnswer: Sendable {
    /// The `ElicitResult` object.
    case result(JSONView)
    /// No answer: the client answered with an error, the call was cancelled or the connection ended.
    case cancelled
}

/// A fixed `{"action":"cancel"}` result, for elicitations that end without the client's answer.
enum CancelledElicitation {
    /// The parsed document.
    static let view: JSONView? = try? JSONDocument.parse(Array(#"{"action":"cancel"}"#.utf8)).root
}
