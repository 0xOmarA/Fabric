import FabricJSON
import FabricTestServer
import Synchronization
import Testing

/// The `/sync` requests of a world's runtimes, answered one at a time by ordinal: each answer waits for the request
/// after the ones already answered, requires that it arrived and that the answer reached exactly that request, so a
/// test never answers an older parked `/sync`, a request of an earlier runtime, or nothing at all.
final class SyncAnswers: Sendable {
    /// The world's homeserver.
    private let server: MemoryHomeserver
    /// How many `/sync` requests the server had received when the world last answered one: the next answer waits for
    /// the one after.
    private let answered = Mutex(0)

    /// Answers for `server`, none answered yet.
    init(server: MemoryHomeserver) {
        self.server = server
    }

    /// Waits for the `/sync` after the ones answered, answers it with `body` and requires that the answer reached it.
    func answerNext(with body: JSONValue) async throws {
        try await answer(ordinal: answered.withLock { $0 } + 1, with: body)
    }

    /// The ordinal of the next `/sync` the server receives, read before a new runtime starts, so the answer goes to that
    /// runtime's own first request and never to one its predecessor made.
    func nextOrdinal() -> Int {
        server.count(matching: .sync) + 1
    }

    /// Answers the first `/sync` after the ones answered that the server left parked, as `answerFirstParked(from:with:)`
    /// does: the server answers a long poll itself once its clock passes the poll's timeout.
    func answerNextParked(with body: JSONValue) async throws {
        try await answerFirstParked(from: answered.withLock { $0 } + 1, with: body)
    }

    /// Answers the first `/sync` from number `ordinal` on that the server left parked with `body`, requiring that the
    /// answer reached it: a new runtime's first request catches up with `timeout=0`, which the server's long-poll rule
    /// answers on arrival, so the request it answers is that runtime's first parked one, never its predecessor's.
    func answerFirstParked(from ordinal: Int, with body: JSONValue) async throws {
        var next = ordinal
        while true {
            let wait = await server.awaitRequest(.sync, count: next)
            guard case .arrived(let arrived) = wait else {
                Issue.record("/sync number \(next) never arrived: \(wait)")
                throw SyncAnswerFailure.notArrived
            }
            if case .parked = arrived.disposition {
                let landed = try #require(server.answer(.sync, with: .ok(body)))
                try #require(landed.id == arrived.id)
                answered.withLock { $0 = next }
                return
            }
            next += 1
        }
    }

    /// Waits for `/sync` number `ordinal`, answers it with `body` and requires that the answered exchange is that one.
    func answer(ordinal: Int, with body: JSONValue) async throws {
        let wait = await server.awaitRequest(.sync, count: ordinal)
        guard case .arrived(let awaited) = wait else {
            Issue.record("/sync number \(ordinal) never arrived: \(wait)")
            throw SyncAnswerFailure.notArrived
        }
        let landed = try #require(server.answer(.sync, with: .ok(body)))
        try #require(landed.id == awaited.id)
        answered.withLock { $0 = ordinal }
    }
}

/// Why a `/sync` could not be answered.
enum SyncAnswerFailure: Error {
    /// The awaited request never arrived: the wait was cancelled or the server shut down.
    case notArrived
}
