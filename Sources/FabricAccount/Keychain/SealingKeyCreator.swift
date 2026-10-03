package import FabricCore
internal import FabricCrypto
package import FabricStore

/// Creates sealing keys for new stores (EI 1.6). The only capability that adds a sealing-key item.
///
/// Its initialiser is internal to FabricAccount, so no other target (the agent role, the runtime) can construct
/// one, and inside FabricAccount it is constructed only by the app's login flow (`Login/`, PLAN W4.3): the test
/// `agentCannotConstructSealingKeyCreator` holds every construction to that folder and this file, so no code
/// path, and no code in the agent, can create or replace a sealing key (C6, attack R1-B8). Creation runs before
/// the store exists (C29: key before database) and never overwrites: an existing item is `duplicateItem`.
///
/// ```swift
/// let created = try await creator.createSealingKey(account, storeID: newStoreID)
/// // write identity_binding with created.keyCheck, then create the store sealed under created.sealingKey
/// ```
package struct SealingKeyCreator: Sendable {
    /// The custodian whose thread the call uses.
    private let custodian: KeyCustodian

    /// A creator over `custodian`; constructed only by the login flow.
    init(custodian: KeyCustodian) {
        self.custodian = custodian
    }

    /// Creates the item for a new store with a fresh random key at watermark 0. Fails on `errSecDuplicateItem`
    /// instead of overwriting. Login is user-initiated, so the call waits for the keychain's answer.
    package func createSealingKey(_ account: AccountKey, storeID: StoreID) async throws(CustodyFailure) -> CreatedSealingKey {
        let material = RandomBytes.secret(count: 32)
        let item: SealingItem
        do {
            item = try SealingItem(storeID: storeID, keyMaterial: material, watermark: .initial)
        } catch {
            throw .itemMismatched(.malformed(.wrongLength(material.count)))
        }
        let name = custodian.namespace.sealingKeyItem(account)
        let value = item.encoded()
        let wait = await custodian.perform(on: name, account: account, deadline: .userInitiated) { backend in
            backend.add(name, value: value)
        }
        switch wait {
        case .answered(let status):
            switch status.outcome {
            case .success: return CreatedSealingKey(sealingKey: item.sealingKey, keyCheck: KeyCheck.of(item))
            case .duplicateItem: throw .duplicateItem
            case .unavailable(let reason): throw .unavailable(reason)
            case .itemNotFound: throw .unavailable(.transient(code: status.code))
            }
        case .deadlinePassed:
            throw .unavailable(.interactionRequired)
        case .cancelled:
            throw .cancelled
        }
    }
}

/// A sealing key just created for a new store, with the key check the store's binding row records.
package struct CreatedSealingKey: Sendable, CustomReflectable {
    /// The key the new store is sealed under.
    package let sealingKey: SealingKey
    /// `identity_binding.key_check` for the new store.
    package let keyCheck: KeyCheck

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}
