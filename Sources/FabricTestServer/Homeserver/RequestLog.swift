package import FabricTestTime

/// The identity of one exchange in a `MemoryHomeserver`'s request log: its position, counted from zero in arrival
/// order.
package struct ServerExchangeID: Sendable, Hashable, Comparable {
    /// The position in the log.
    package let position: Int

    /// The exchange at `position`.
    init(position: Int) {
        self.position = position
    }

    /// Orders by arrival.
    package static func < (lhs: ServerExchangeID, rhs: ServerExchangeID) -> Bool { lhs.position < rhs.position }
}

/// One request the server received and what became of it, as the request log keeps it.
package struct ServerExchange: Sendable, Equatable {
    /// Its identity.
    package let id: ServerExchangeID
    /// The request.
    package let request: ServerRequest
    /// The server clock when it arrived.
    package let arrivedAt: ManualClock.Instant
    /// Parked, or how it ended.
    package let disposition: ExchangeDisposition
}

/// Where an exchange stands.
package enum ExchangeDisposition: Sendable, Equatable {
    /// Waiting for an answer.
    case parked
    /// Answered with this status by `source`.
    case answered(status: Int, by: AnswerSource)
    /// Failed at the transport by `source`.
    case failed(ServerFault, by: AnswerSource)
    /// Its caller's task was cancelled while it was parked.
    case withdrawn
    /// Its answer was ready when its caller's crash-world incarnation was already dead: nothing was delivered.
    case undeliverable
    /// Its caller's crash-world incarnation died while it was parked (`MemoryHomeserver.closeConnections(of:)`): the
    /// connection closed, as a dead process's sockets do, and nothing was delivered.
    case callerDied
}

/// Who answered an exchange.
package enum AnswerSource: Sendable, Hashable {
    /// An outcome the test queued for the next matching request (`enqueue`).
    case queued
    /// A standing answer (`answerAlways`).
    case standing
    /// The test answering a parked request (`answer`, `fail`).
    case test
    /// The stateful route of this name.
    case route(String)
    /// A stimulus through `update(_:)`.
    case stimulus
    /// The long-poll rule: the server clock passed the request's `timeout` (or it was `0`), so the server answered an
    /// empty `/sync` that keeps `next_batch` at `since`.
    case longPollTimeout
    /// The server shut down with the request parked.
    case shutDown
}

/// How `MemoryHomeserver.awaitRequest` ended.
package enum RequestWait: Sendable, Equatable {
    /// The awaited request arrived.
    case arrived(ServerExchange)
    /// The waiting task was cancelled first.
    case cancelled
    /// The server shut down first.
    case shutDown
}
