package import FabricStore

/// The account's own user and this Mac's device for it, as the store's binding row names them (agent access 6.0, 15.12
/// `get_my_profile`'s `user_id` and `device_id`): an account-wide read model agent access may vend. It names no room,
/// so the grant's room filter has nothing to hide in it.
///
/// ```swift
/// let facts = account.read(OwnAccountFacts.self)
/// guard case .bound(let user, let device) = try await facts.identity() else { ... }
/// ```
package struct OwnAccountFacts: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool

    /// The facts over `scope`'s readers.
    package init(scope: AccountReadScope) {
        readers = scope.readers
    }

    /// The bound user and device.
    package func identity() async throws(StoreFailure) -> BindingIdentity {
        try await readers.read { snapshot throws(StoreFailure) in try IdentityBindingStore.identity(in: snapshot) }.value
    }
}
