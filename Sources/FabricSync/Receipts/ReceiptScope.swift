package import FabricStore

/// Which timeline a receipt or an own marker applies to (spec threaded read receipts; `receipt.thread`,
/// `receipt_outbox.thread`, DC 3.4).
///
/// The stored form pairs `ReceiptThread` with `thread_root_nid`, whose `-1` placeholder exists only so the
/// composite primary key stays unique (DC 22, row 22.10); this enum is the only way the repository layer
/// exposes it.
package enum ReceiptScope: Sendable, Hashable {
    /// An unthreaded receipt: it covers the main timeline and every thread.
    case unthreaded
    /// The main timeline (`thread_id: main`).
    case main
    /// One thread (`thread_id` is the root's event ID).
    case thread(root: EventNid)

    /// The stored code.
    var code: ReceiptThread {
        switch self {
        case .unthreaded: .unthreaded
        case .main: .main
        case .thread: .thread
        }
    }

    /// The stored `thread_root_nid`: the root, or the `-1` placeholder.
    var rootValue: Int64 {
        switch self {
        case .unthreaded, .main: -1
        case .thread(let root): root.value
        }
    }

    /// Whether a receipt of this scope moves the read position of `scope` (DC 11.3): unthreaded receipts
    /// cover every timeline, a main receipt only main, a thread receipt only its thread.
    func covers(_ scope: TimelineScope) -> Bool {
        switch (self, scope) {
        case (.unthreaded, _), (.main, .main): true
        case (.thread(let root), .thread(let other)): root == other
        case (.main, .thread), (.thread, .main): false
        }
    }

    /// The scope a stored code and root denote; a root that disagrees with the code is a corrupt row.
    init(code: ReceiptThread, root: Int64, row: borrowing RowCursor) throws(StoreFailure) {
        switch code {
        case .unthreaded: self = .unthreaded
        case .main: self = .main
        case .thread:
            do {
                self = .thread(root: try EventNid(root))
            } catch {
                throw row.failure(1, .outOfRange)
            }
        }
    }
}
