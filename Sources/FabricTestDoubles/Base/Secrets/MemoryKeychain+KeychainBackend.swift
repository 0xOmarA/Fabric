package import FabricAccount
package import FabricCore
package import FabricTestStore

/// FabricTestStore's `MemoryKeychain` as the backend FabricAccount's `KeyCustodian` calls (EI 1.6), so suites above
/// FabricRuntime share one Keychain double that drops the calls of a dead crash-world incarnation (CR-W13-32). The
/// double itself sits in FabricTestStore, below FabricAccount, which is why its items and statuses are its own and
/// this extension maps them.
extension MemoryKeychain: KeychainBackend {
    /// Reads the item.
    package func read(_ item: KeychainItemName) -> KeychainRead {
        switch read(MemoryKeychainItem(item)) {
        case .found(let bytes): .found(SecretBytes(bytes))
        case .failed(let status): .failed(KeychainStatus(status))
        }
    }

    /// Adds without replacing.
    package func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        KeychainStatus(add(MemoryKeychainItem(item), bytes: value.withSecretBytes { $0 }))
    }

    /// Replaces an existing item.
    package func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        KeychainStatus(update(MemoryKeychainItem(item), bytes: value.withSecretBytes { $0 }))
    }

    /// Deletes the item.
    package func delete(_ item: KeychainItemName) -> KeychainStatus {
        KeychainStatus(delete(MemoryKeychainItem(item)))
    }

    /// Writes an item as login left it (test set-up).
    package func place(_ item: KeychainItemName, bytes: [UInt8]) {
        place(MemoryKeychainItem(item), bytes: bytes)
    }

    /// The item's value, if any (a test's look at the Keychain).
    package func value(of item: KeychainItemName) -> [UInt8]? {
        value(of: MemoryKeychainItem(item))
    }
}

extension MemoryKeychainItem {
    /// The double's name of a Keychain item.
    package init(_ item: KeychainItemName) {
        self.init(service: item.service, account: item.account)
    }
}

extension KeychainStatus {
    /// The `OSStatus` the system Keychain returns for a double's status.
    package init(_ status: MemoryKeychainStatus) {
        switch status {
        case .success: self = .success
        case .itemNotFound: self = .itemNotFound
        case .duplicateItem: self = .duplicateItem
        case .interactionNotAllowed: self = .interactionNotAllowed
        }
    }
}
