import CryptoKit
import FabricAPI
internal import FabricCore
import Foundation
internal import Synchronization

/// Every exchange on the wire, and the shareable reads among them by single-flight key (ES 1.3.5).
///
/// Epochs and yields walk the table to cancel requests without a response byte; a read finds an identical
/// read in flight here and joins it. Entries leave when the transport completes their exchange, from the
/// completion's thread, so the table is `Mutex`-guarded and entries die with their requests (C80).
final class InFlightTable: Sendable {
    /// The table.
    private let state = Mutex(TableState())
    /// Exchanges in the table (`net.inFlight`, backbone 6.4).
    private let exchanges: LiveCounter
    /// Shareable exchanges listed by key (`net.singleFlight`, backbone 6.4).
    private let shared: LiveCounter
    /// Moves each time an exchange is added or removed, for a test's settle that waits for the table to change
    /// (`RequestCoordinator.exchangeChange(since:)`) instead of reading it again in a loop.
    let changes = WakeSignal()

    /// An empty table counting its entries in `census`.
    init(census: ResourceCensus = .standalone()) {
        exchanges = census.counter(CensusName("net.inFlight"))
        shared = census.counter(CensusName("net.singleFlight"))
    }

    /// Joins the shareable exchange of `key`, if one is in flight and still takes callers; `nil` sends the
    /// caller to start its own exchange. An exchange whose cancellation is decided stays listed until the
    /// transport completes it, so the refusal is made by the exchange under its own lock, where it cannot
    /// race the detach of its last caller.
    func join(_ key: SingleFlightKey) -> ExchangeAttachment? {
        let shared = state.withLock { state in state.byKey[key].flatMap { state.exchanges[$0] } }
        return shared.flatMap { exchange in
            exchange.join().map { ExchangeAttachment(exchange: exchange, ticket: $0) }
        }
    }

    /// Adds an exchange, shareable under `key` when given.
    func insert(_ exchange: Exchange, sharedAs key: SingleFlightKey?) {
        state.withLock { state in
            let counts = state.counts
            state.exchanges[exchange.id] = exchange
            if let key {
                state.byKey[key] = exchange.id
                state.keyOf[exchange.id] = key
            }
            follow(from: counts, to: state.counts)
        }
        changes.notify()
    }

    /// Removes a completed exchange.
    func remove(_ exchange: Exchange) {
        state.withLock { state in
            let counts = state.counts
            state.exchanges[exchange.id] = nil
            if let key = state.keyOf.removeValue(forKey: exchange.id), state.byKey[key] == exchange.id {
                state.byKey[key] = nil
            }
            follow(from: counts, to: state.counts)
        }
        changes.notify()
    }

    /// Moves the census counters with the table's sizes.
    private func follow(from before: TableCounts, to after: TableCounts) {
        exchanges.moved(from: before.exchanges, to: after.exchanges)
        shared.moved(from: before.shared, to: after.shared)
    }

    /// Every exchange in flight.
    var all: [Exchange] {
        state.withLock { Array($0.exchanges.values) }
    }

    /// The next exchange identity.
    func nextID() -> Int {
        state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
    }
}

/// A caller attached to an exchange: the exchange and the ticket that names the caller in it.
struct ExchangeAttachment: Sendable {
    /// The exchange.
    let exchange: Exchange
    /// The caller's ticket, for `Exchange.outcome(for:)` and `Exchange.detach(_:)`.
    let ticket: Int
}

/// The identity of a shareable read: scope, operation, encoded path and canonical query, the SHA-256 of the body
/// (ES 1.3.5), and the token generation it is sent with.
struct SingleFlightKey: Sendable, Hashable {
    /// Whose request.
    let scope: RequestScope
    /// The operation.
    let operation: OperationID
    /// The path with the query items sorted by name and value.
    let canonicalTarget: String
    /// The SHA-256 of the body bytes.
    let bodyDigest: [UInt8]
    /// The token generation the read carries (`sent(with:)`); `none` until the coordinator granted its authorization.
    private(set) var authorization = AuthorizationUsed.none

    /// The key of a read of `operation` with `path`, `query` and `body`.
    init(scope: RequestScope, operation: OperationID, path: String, query: [QueryItem], body: [UInt8]) {
        self.scope = scope
        self.operation = operation
        let sortedQuery = query.sorted { $0.name != $1.name ? $0.name < $1.name : $0.value < $1.value }
        canonicalTarget = path + "?" + sortedQuery.map(\.encoded).joined(separator: "&")
        bodyDigest = body.isEmpty ? Self.emptyDigest : Array(SHA256.hash(data: Data(body)))
    }

    /// The key of this read sent with `used`. Reads share an exchange only when they carry the same token generation:
    /// the answer to a request sent with an older token is that token's answer, and a caller holding a newer one that
    /// took it would report a rejection of the older token as one of its own, refreshing a token nobody rejected.
    func sent(with used: AuthorizationUsed) -> SingleFlightKey {
        var key = self
        key.authorization = used
        return key
    }
}

/// The digest of the empty body, computed once.
extension SingleFlightKey {
    /// SHA-256 of no bytes.
    fileprivate static let emptyDigest = Array(SHA256.hash(data: Data()))
}

/// The table's contents.
private struct TableState {
    /// Exchanges by identity.
    var exchanges: [Int: Exchange] = [:]
    /// Shareable exchanges by key.
    var byKey: [SingleFlightKey: Int] = [:]
    /// The key of each shareable exchange.
    var keyOf: [Int: SingleFlightKey] = [:]
    /// The last identity issued.
    var lastID = 0

    /// The sizes the census follows.
    var counts: TableCounts {
        TableCounts(exchanges: exchanges.count, shared: byKey.count)
    }
}

/// The sizes of the table the census counts.
private struct TableCounts {
    /// Exchanges in flight.
    let exchanges: Int
    /// Shareable exchanges by key.
    let shared: Int
}
