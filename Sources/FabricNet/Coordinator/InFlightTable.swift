import CryptoKit
import FabricAPI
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

    /// An empty table.
    init() {}

    /// The shareable exchange of `key`, if one is in flight.
    func shared(_ key: SingleFlightKey) -> Exchange? {
        state.withLock { state in state.byKey[key].flatMap { state.exchanges[$0] } }
    }

    /// Adds an exchange, shareable under `key` when given.
    func insert(_ exchange: Exchange, sharedAs key: SingleFlightKey?) {
        state.withLock { state in
            state.exchanges[exchange.id] = exchange
            if let key {
                state.byKey[key] = exchange.id
                state.keyOf[exchange.id] = key
            }
        }
    }

    /// Removes a completed exchange.
    func remove(_ exchange: Exchange) {
        state.withLock { state in
            state.exchanges[exchange.id] = nil
            if let key = state.keyOf.removeValue(forKey: exchange.id), state.byKey[key] == exchange.id {
                state.byKey[key] = nil
            }
        }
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

/// The identity of a shareable read: scope, operation, encoded path and canonical query, and the SHA-256 of
/// the body (ES 1.3.5).
struct SingleFlightKey: Sendable, Hashable {
    /// Whose request.
    let scope: RequestScope
    /// The operation.
    let operation: OperationID
    /// The path with the query items sorted by name and value.
    let canonicalTarget: String
    /// The SHA-256 of the body bytes.
    let bodyDigest: [UInt8]

    /// The key of a read of `operation` with `path`, `query` and `body`.
    init(scope: RequestScope, operation: OperationID, path: String, query: [QueryItem], body: [UInt8]) {
        self.scope = scope
        self.operation = operation
        let sortedQuery = query.sorted { $0.name != $1.name ? $0.name < $1.name : $0.value < $1.value }
        canonicalTarget = path + "?" + sortedQuery.map(\.encoded).joined(separator: "&")
        bodyDigest = body.isEmpty ? Self.emptyDigest : Array(SHA256.hash(data: Data(body)))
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
}
