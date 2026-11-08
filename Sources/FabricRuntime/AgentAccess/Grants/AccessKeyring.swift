package import FabricCore
package import FabricStore

/// Where agent access reads one account's sealing key (agent access 4.3, 4.8): EI's custodian hands out one
/// `SealingKeyProvider` per account, and both roles pass it here, so the app's writer and the agent's reader derive the
/// same keys from the same key and neither holds a key of its own.
package protocol AccountSealingSource: Sendable {
    /// The sealing key of `account` as this process currently knows it.
    func sealing(for account: AccountKey) -> any SealingKeyProvider
}

/// What an agent-access MAC authenticates (agent access 4.3, 4.7, 11): each purpose has its own key, derived from the
/// account's sealing key with its own HKDF `info`, so a MAC made for one purpose never verifies for another.
package enum AccessMACPurpose: Sendable, Hashable, CaseIterable {
    /// The account's grant set, anchored in the Keychain item `agent-access.grant-anchor`.
    case grantAnchor
    /// A step answer or a control request (`clear_activity_before`, `forget_all`) in `access_control`.
    case control
    /// An `access_request` row of `agent.sqlite`.
    case request
    /// The conversation digest of a counted `access_activity` row.
    case activity

    /// The FabricStore purpose whose label is AA 4.8's `info`.
    var derived: DerivedKeyPurpose {
        switch self {
        case .grantAnchor: .agentAccessGrantAnchor
        case .control: .agentAccessControl
        case .request: .agentAccessRequest
        case .activity: .agentAccessActivity
        }
    }
}

/// A 32-byte HMAC-SHA256 one role writes and the other checks (agent access 4.3, 11).
package struct AccessMAC: Sendable, Hashable {
    /// Exactly 32 bytes.
    package let bytes: [UInt8]

    /// Wraps 32 bytes; any other count is refused, so a truncated or padded stored MAC reads as damaged.
    package init(bytes: [UInt8]) throws(IdentifierLengthError) {
        guard bytes.count == 32 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// Wraps a code the keyring just computed, which is always 32 bytes.
    fileprivate init(computed bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// One account's agent-access keys as the registry module and `agent.sqlite` use them (agent access 4.3, 4.8, 11): the
/// MACs of its grant anchor, control rows and request rows, and the sealing of grant bodies and activity details with
/// the sealing codec of BB 3.1. Every use reads the provider at that moment, so a locked Keychain is
/// `sealingKeyUnavailable`, never a MAC under a stale key.
package struct AccessKeyring: Sendable {
    /// The account.
    package let account: AccountKey
    /// Its sealing key.
    private let sealing: any SealingKeyProvider

    /// The keyring of `account` over its sealing key.
    package init(account: AccountKey, sealing: any SealingKeyProvider) {
        self.account = account
        self.sealing = sealing
    }

    /// The keyring of `account` from `source`.
    package init(account: AccountKey, source: any AccountSealingSource) {
        self.init(account: account, sealing: source.sealing(for: account))
    }

    /// The MAC of `message` for `purpose`.
    package func mac(_ purpose: AccessMACPurpose, over message: [UInt8]) throws(StoreFailure) -> AccessMAC {
        AccessMAC(computed: try sealing.derivedKey(purpose.derived).authenticationCode(for: message))
    }

    /// Whether `mac` is the MAC of `message` for `purpose`, compared in constant time.
    package func verifies(_ mac: AccessMAC, _ purpose: AccessMACPurpose, over message: [UInt8]) throws(StoreFailure) -> Bool {
        try sealing.derivedKey(purpose.derived).authenticates(mac.bytes, for: message)
    }

    /// Seals `plaintext` for the row `rowKey` of `column`.
    package func seal(_ plaintext: [UInt8], column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> SealedBlob {
        try sealing.seal(plaintext, column: column, rowKey: rowKey)
    }

    /// Opens `blob` sealed for the row `rowKey` of `column`; a blob of another row, column or account is `corruptRow`.
    package func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8] {
        try sealing.unseal(blob, column: column, rowKey: rowKey)
    }
}
