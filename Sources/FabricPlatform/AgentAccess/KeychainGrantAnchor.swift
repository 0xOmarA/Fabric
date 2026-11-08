package import FabricAccount
internal import FabricCore
package import FabricRuntime

/// The Keychain item `agent-access.grant-anchor` (agent access 4.3, CR-W12-51): one generic-password item in the login
/// Keychain, access limited to Fabric's designated requirement by EI's custody rules, holding for each account with
/// grant rows the MACs of its grant set as last written (`current`) and as being written (`next`).
///
/// This is the item's reader, which the agent's `AgentAccessGrants` holds: it can only read. The app writes the item
/// through `AccessGrantWriter` with `KeychainGrantAnchorWriter` (stage, rows, promote), a separate type that lint L36
/// (AA-L6) refuses in every file the agent role builds from. The value is not secret (MACs under keys derived from
/// each account's sealing key), but EI's backend carries every item value as `SecretBytes`, so this file is on
/// `scripts/reveal-allowlist.txt` for the one read of the value. Production passes EI's system backend; tests pass the
/// memory Keychain, so no test touches the login Keychain.
///
/// ```swift
/// let anchor = KeychainGrantAnchor(backend: SystemKeychain(), item: namespace.grantAnchorItem)
/// let contents = try await anchor.contents()
/// ```
package struct KeychainGrantAnchor: GrantAnchorReading {
    /// The Keychain.
    private let backend: any KeychainBackend
    /// The item.
    private let item: KeychainItemName

    /// The anchor `item` in `backend`.
    package init(backend: any KeychainBackend, item: KeychainItemName) {
        self.backend = backend
        self.item = item
    }

    /// The item's contents: `missing` only for `errSecItemNotFound`, never for a Keychain that could not answer.
    package func contents() throws(GrantAnchorFailure) -> GrantAnchorContents {
        switch backend.read(item) {
        case .found(let value):
            return value.withSecretBytes { bytes in GrantAnchorCodec.decode(Array(bytes)) }
        case .failed(let status):
            switch status.outcome {
            case .itemNotFound: return .missing
            case .unavailable: throw .unavailable
            case .success, .duplicateItem: throw .keychain(code: status.code)
            }
        }
    }
}
