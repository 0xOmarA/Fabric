package import FabricAccount
package import FabricCore
package import FabricRuntime

/// The Keychain item `agent-access.grant-anchor` (agent access 4.3, CR-W12-51): one generic-password item in the login
/// Keychain, access limited to Fabric's designated requirement by EI's custody rules, holding for each account with
/// grant rows the MACs of its grant set as last written (`current`) and as being written (`next`).
///
/// The app writes it through `AccessGrantWriter` (stage, rows, promote); the agent only reads. The value is not secret
/// (MACs under keys derived from each account's sealing key), but EI's backend carries every item value as
/// `SecretBytes`, so this file is on `scripts/reveal-allowlist.txt` for the one read and one write of the value.
/// Production passes EI's system backend; tests pass the memory Keychain, so no test touches the login Keychain.
///
/// ```swift
/// let anchor = KeychainGrantAnchor(backend: SystemKeychain(), item: namespace.grantAnchorItem)
/// let contents = try await anchor.contents()
/// ```
package actor KeychainGrantAnchor: GrantAnchorWriting {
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

    /// Stores `next` as `account`'s next entry, keeping its current one.
    package func stage(_ next: AccessMAC, for account: AccountKey) throws(GrantAnchorFailure) {
        var entries = try writableEntries()
        entries[account] = GrantAnchorEntry(current: entries[account]?.current, next: next)
        try write(entries)
    }

    /// Promotes `account`'s next entry to current.
    package func promote(_ account: AccountKey) throws(GrantAnchorFailure) {
        var entries = try writableEntries()
        guard let next = entries[account]?.next else {
            return
        }
        entries[account] = GrantAnchorEntry(current: next, next: nil)
        try write(entries)
    }

    /// Removes `account`'s entry.
    package func remove(_ account: AccountKey) throws(GrantAnchorFailure) {
        var entries = try writableEntries()
        guard entries.removeValue(forKey: account) != nil else {
            return
        }
        try write(entries)
    }

    /// Deletes the item.
    package func deleteAll() throws(GrantAnchorFailure) {
        let status = backend.delete(item)
        switch status.outcome {
        case .success, .itemNotFound: return
        case .unavailable: throw .unavailable
        case .duplicateItem: throw .keychain(code: status.code)
        }
    }

    /// The entries the writer starts from: none for a missing item, and none for a value it cannot read, which the
    /// writer then replaces (the user's review rewrites every grant, 4.3).
    private func writableEntries() throws(GrantAnchorFailure) -> [AccountKey: GrantAnchorEntry] {
        switch try contents() {
        case .present(let entries): entries
        case .missing, .unreadable: [:]
        }
    }

    /// Writes `entries`: adds the item when it is missing, otherwise replaces its value.
    private func write(_ entries: [AccountKey: GrantAnchorEntry]) throws(GrantAnchorFailure) {
        let value = SecretBytes(GrantAnchorCodec.encode(entries))
        var status = backend.update(item, value: value)
        if status.outcome == .itemNotFound {
            status = backend.add(item, value: value)
        }
        switch status.outcome {
        case .success: return
        case .unavailable: throw .unavailable
        case .itemNotFound, .duplicateItem: throw .keychain(code: status.code)
        }
    }
}
