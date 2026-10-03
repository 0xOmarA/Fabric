internal import Foundation
internal import Security

/// The Keychain operations behind PN-P5 and EI's custody checks K12 and K13, on generic-password items of the
/// service `<bundle id>.probe` in the login keychain.
///
/// No call here takes an out-pointer: under strict memory safety an out-pointer needs `unsafe`, which only the
/// island files of backbone 1.6 may contain (`KeychainCalls.swift` belongs to FabricAccount, which does not exist
/// yet in wave 0). A read therefore requests the item's data and discards the result, so it reports the status
/// of the data access without the bytes; the suite's doc comments name this a weaker oracle.
enum KeychainProbe {
    /// The item that stands in for EI's sealing-key custody item: the UI role creates it, the headless role reads
    /// and updates it.
    static let custodyAccount = "custody"

    /// A separate item that only the shell-launched write of K13 adds, so that check never touches the custody
    /// item.
    static let shellWriteAccount = "shell-write"

    /// Performs `operation` on the probe items of `bundleIdentifier` and returns the record values: the
    /// operation and the `OSStatus` of each call.
    static func perform(_ operation: KeychainOperation, bundleIdentifier: String) -> [String: String] {
        let service = "\(bundleIdentifier).probe"
        return switch operation {
        case .create:
            [
                "operation": operation.rawValue,
                "deleteStatus": String(SecItemDelete(query(service: service, account: custodyAccount))),
                "status": String(add(service: service, account: custodyAccount)),
            ]
        case .read:
            ["operation": operation.rawValue, "status": String(read(service: service, account: custodyAccount))]
        case .update:
            ["operation": operation.rawValue, "status": String(update(service: service, account: custodyAccount))]
        case .delete:
            [
                "operation": operation.rawValue,
                "status": String(SecItemDelete(query(service: service, account: custodyAccount))),
                "shellWriteStatus": String(SecItemDelete(query(service: service, account: shellWriteAccount))),
            ]
        }
    }

    /// Adds the separate shell-write item (K13); the record values carry the `SecItemAdd` status.
    static func writeShellItem(bundleIdentifier: String) -> [String: String] {
        ["operation": "write", "status": String(add(service: "\(bundleIdentifier).probe", account: shellWriteAccount))]
    }

    /// The query that names one probe item.
    private static func query(service: String, account: String) -> CFDictionary {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ] as CFDictionary
    }

    /// Adds an item holding 32 fresh random bytes.
    private static func add(service: String, account: String) -> OSStatus {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: randomBytes(),
        ]
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    /// Queries an item with its data requested, so the keychain must decrypt it for this process.
    private static func read(service: String, account: String) -> OSStatus {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(request as CFDictionary, nil)
    }

    /// Replaces an item's data with 32 fresh random bytes.
    private static func update(service: String, account: String) -> OSStatus {
        SecItemUpdate(query(service: service, account: account), [kSecValueData as String: randomBytes()] as CFDictionary)
    }

    /// 32 bytes from the system random number generator.
    private static func randomBytes() -> Data {
        Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
    }
}
