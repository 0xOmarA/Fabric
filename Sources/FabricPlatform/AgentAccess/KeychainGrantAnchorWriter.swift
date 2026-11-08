package import FabricAccount
package import FabricCore
package import FabricRuntime

/// The app's writer of the Keychain item `agent-access.grant-anchor` (agent access 4.3): `AccessGrantWriter` stages an
/// account's next MAC, writes the rows, then promotes it, and Forget All Apps deletes the item. Only the app role builds
/// one; lint L36 (AA-L6) refuses this type in `FabricAgentAccess`, `FabricAgentRole` and every other file of
/// `FabricPlatform/AgentAccess`, so no agent-process code can write the anchor. It reads the item through
/// `KeychainGrantAnchor`, so the one reveal of the value stays in that file.
///
/// ```swift
/// let anchor = KeychainGrantAnchorWriter(backend: SystemKeychain(), item: namespace.grantAnchorItem)
/// try await anchor.stage(mac, for: account)
/// ```
package actor KeychainGrantAnchorWriter: GrantAnchorWriting {
    /// The Keychain.
    private let backend: any KeychainBackend
    /// The item.
    private let item: KeychainItemName
    /// The item's reader.
    private let reader: KeychainGrantAnchor

    /// The writer of the anchor `item` in `backend`.
    package init(backend: any KeychainBackend, item: KeychainItemName) {
        self.backend = backend
        self.item = item
        reader = KeychainGrantAnchor(backend: backend, item: item)
    }

    /// The item's contents, as the reader reads them.
    package func contents() throws(GrantAnchorFailure) -> GrantAnchorContents {
        try reader.contents()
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
