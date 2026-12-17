internal import FabricCore
package import FabricSync
internal import FabricStore
internal import FabricNotify
internal import os

/// A conversation override takes precedence. Read the account only for an untouched switch. When the
/// process has no access to conversation settings (notification actions), always submit a private receipt.
package enum ReceiptKindRule {
    package static func kind(conversation: Bool?, readers: () async -> ReaderLookup) async -> OwnReceiptKind {
        if let conversation { return conversation ? .read : .readPrivate }
        guard case .readers(let pool) = await readers() else { return .readPrivate }
        do {
            let visibility = try await pool.read { snapshot throws(StoreFailure) in
                try LedgerPreferences.read(in: snapshot).receipts
            }.value
            switch visibility {
            case .publicReceipt: return .read
            case .privateReceipt: return .readPrivate
            }
        } catch {
            Log.ui.error("the receipt preference could not be read: \(cases: error)")
            return .readPrivate
        }
    }
}
