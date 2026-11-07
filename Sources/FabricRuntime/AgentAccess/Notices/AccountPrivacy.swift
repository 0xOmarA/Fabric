package import FabricCore
package import FabricNotify
internal import FabricStore

/// An account's notification privacy level (PN 1.7.10), read from its store whoever owns it; an unreadable store
/// reads as `hidden`, so a notice never shows more than the user allowed.
package enum AccountPrivacy {
    /// The level of `account`.
    package static func level(of account: AccountKey, in accounts: ProcessAccess) async -> NotificationPrivacy {
        guard case .readers(let readers) = await accounts.readers(for: account) else {
            return .hidden
        }
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try LedgerPreferences.read(in: snapshot) }.value.privacy
        } catch {
            return .hidden
        }
    }
}
