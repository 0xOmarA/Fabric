package import FabricAPI
internal import Synchronization

/// The head of a download's response, recorded by the transport the moment it arrives.
///
/// A failed exchange reaches the coordinator only as a classified `NetworkFailure`, without its headers, yet
/// whether the bytes already written can be continued later depends on them (`Accept-Ranges`, `ETag`,
/// `Last-Modified`, `Content-Range`; ES 1.3.8). The coordinator hands one record to each download exchange
/// through its `FileBodyPlan` and reads it after the exchange ended, however it ended. A `Mutex`-guarded class
/// because the transport writes it from its own threads; two records are equal only when they are the same
/// object.
package final class ResponseHeadRecord: Sendable, Hashable {
    /// The head, once it arrived.
    private let recorded = Mutex<ResponseHead?>(nil)

    /// An empty record.
    package init() {}

    /// The head, or `nil` when the exchange ended before one arrived.
    package var head: ResponseHead? {
        recorded.withLock { $0 }
    }

    /// Stores the head; the transport calls it once per exchange.
    package func record(_ head: ResponseHead) {
        recorded.withLock { $0 = head }
    }

    /// Identity: one record belongs to one exchange.
    package static func == (lhs: ResponseHeadRecord, rhs: ResponseHeadRecord) -> Bool {
        lhs === rhs
    }

    /// Hashes the identity.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// The status and headers of a response.
package struct ResponseHead: Sendable {
    /// The HTTP status.
    package let status: Int
    /// The headers.
    package let headers: ResponseHeaders

    /// A head of `status` with `headers`.
    package init(status: Int, headers: ResponseHeaders) {
        self.status = status
        self.headers = headers
    }
}
