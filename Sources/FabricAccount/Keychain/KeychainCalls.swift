package import FabricCore
internal import Foundation
internal import Security

/// The login keychain through `SecItem*`, generic-password items in the file-based keychain (EI 1.6).
///
/// This is the unsafe island of backbone 1.6 for the Keychain: `SecItemCopyMatching` returns its value through
/// an out-pointer. Each method blocks its thread for as long as macOS keeps an access dialog open (K2), which is
/// why only `KeyCustodian` calls it, on a dedicated thread with a deadline. The data-protection keychain is not
/// used: without a provisioning profile it is unavailable (backbone 0.3), so items live under ACLs and the
/// same-identity rule of K11 and K12 lets both roles read them silently.
///
/// ```swift
/// let custodian = KeyCustodian(backend: SystemKeychain(), namespace: .channel(BuildIdentity.channel), time: .system)
/// ```
///
/// Safety: `SecItemCopyMatching` writes into a local `CFTypeRef?` that outlives the call, and Swift owns the object it
/// returns; the item's bytes go straight into `SecretBytes`.
package struct SystemKeychain: KeychainBackend {
    /// The login keychain.
    package init() {}

    /// `SecItemCopyMatching` for one item's data.
    package func read(_ item: KeychainItemName) -> KeychainRead {
        var query = Self.identity(of: item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = unsafe SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            return .failed(KeychainStatus(status))
        }
        guard let data = result as? Data else {
            return .failed(KeychainStatus(errSecDecode))
        }
        return .found(SecretBytes(Array(data)))
    }

    /// `SecItemAdd`; an existing item yields `errSecDuplicateItem` and is left unchanged.
    package func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        var attributes = Self.identity(of: item)
        attributes[kSecValueData as String] = value.withSecretBytes { Data($0) }
        return KeychainStatus(SecItemAdd(attributes as CFDictionary, nil))
    }

    /// `SecItemUpdate` of the item's data.
    package func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let changes: [String: Any] = [kSecValueData as String: value.withSecretBytes { Data($0) }]
        return KeychainStatus(SecItemUpdate(Self.identity(of: item) as CFDictionary, changes as CFDictionary))
    }

    /// `SecItemDelete`.
    package func delete(_ item: KeychainItemName) -> KeychainStatus {
        KeychainStatus(SecItemDelete(Self.identity(of: item) as CFDictionary))
    }

    /// The attributes that select exactly one generic-password item.
    private static func identity(of item: KeychainItemName) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: item.service,
            kSecAttrAccount as String: item.account,
        ]
    }
}
