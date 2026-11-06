import FabricJSON
import FabricTestServer
import Synchronization
import Testing

/// The `/sync` stream of a world's runtimes, answered one request at a time: each answer goes to the stream's next
/// request that waits for one, found by arrival order, and is required to land on exactly that exchange, so a test never
/// answers an older parked `/sync`, a request of an earlier runtime, a bootstrap chunk, or nothing at all.
///
/// Two kinds of request share the `/sync` path (DC 6.3, 6.5): the stream's own, and the bootstrap chunks the runtime
/// sends beside it after an initial sync with rooms (no `since`, an inline filter naming the chunk's rooms). They run
/// concurrently, so their arrival order is not fixed: an ordinal over every `/sync`, or "the oldest parked `/sync`",
/// would sometimes pick a chunk. The answers skip chunks, which stay parked, and name the exchange they answer.
final class SyncAnswers: Sendable {
    /// The world's homeserver.
    private let server: MemoryHomeserver
    /// How many `/sync` requests of any kind the answers have looked at: the next answer looks from the one after.
    private let seen = Mutex(0)

    /// Answers for `server`, none looked at yet.
    init(server: MemoryHomeserver) {
        self.server = server
    }

    /// Answers the stream's next `/sync` that waits for an answer with `body`: the first parked stream request after
    /// the ones already looked at, so a catch-up the server's long-poll rule answered on arrival (`timeout=0`, or a long
    /// poll whose timeout the server clock passed) is passed over.
    func answerNext(with body: JSONValue) async throws {
        try await answerFirstParked(from: seen.withLock { $0 } + 1, with: body)
    }

    /// The position the server's next `/sync` will have, read before a new runtime starts, so the answer goes to that
    /// runtime's own first waiting request and never to one its predecessor made.
    func nextOrdinal() -> Int {
        server.count(matching: .sync) + 1
    }

    /// Answers the first parked stream `/sync` from position `ordinal` on with `body`, waiting for each arrival in turn
    /// (event-driven, `awaitRequest`), and requires that the answer landed on that exchange.
    func answerFirstParked(from ordinal: Int, with body: JSONValue) async throws {
        var next = ordinal
        while true {
            let wait = await server.awaitRequest(.sync, count: next)
            guard case .arrived(let arrived) = wait else {
                Issue.record("/sync number \(next) never arrived: \(wait)")
                throw SyncAnswerFailure.notArrived
            }
            seen.withLock { $0 = next }
            if case .parked = arrived.disposition, !Self.isBootstrapChunk(arrived.request) {
                try answer(arrived, with: body)
                return
            }
            next += 1
        }
    }

    /// Answers the parked exchange `exchange` with `body` and requires that it now reads answered by that answer.
    private func answer(_ exchange: ServerExchange, with body: JSONValue) throws {
        server.update { context in
            context.answer(exchange.id, with: .response(.ok(body)))
        }
        let landed = server.exchanges.first { $0.id == exchange.id }
        try #require(landed?.disposition == .answered(status: 200, by: .stimulus), "the answer did not land on /sync \(exchange.id)")
    }

    /// Whether `request` is a bootstrap chunk's `/sync` (DC 6.5): an inline filter whose `room.rooms` names the chunk's
    /// rooms, which the stream's own requests never carry.
    static func isBootstrapChunk(_ request: ServerRequest) -> Bool {
        guard let text = request.queryValue("filter"), text.hasPrefix("{"), let filter = try? JSONDocument.parse(Array(text.utf8)).root.value(),
            case .array = filter[member: "room"][member: "rooms"]
        else {
            return false
        }
        return true
    }
}

/// Why a `/sync` could not be answered.
enum SyncAnswerFailure: Error {
    /// The awaited request never arrived: the wait was cancelled or the server shut down.
    case notArrived
}
