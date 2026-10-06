internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol

/// The secrets one identity operation generated or was given (EI 1.28 step 1, EI 1.6 "Secret-storage key"),
/// committed sealed in `identity_operation.material` before the operation's first request and dropped when it
/// ends.
///
/// One case per shape of operation, so an operation can never find a secret it does not use or miss one it
/// does. The secret-storage key is never persisted anywhere else: a validated recovery key lives here only
/// while its operation runs.
///
/// Layout (inside `CryptoStateCodec`'s per-row version): a tag byte, then fixed 32-byte keys, and a
/// secret-storage key as one length byte followed by its bytes (32 for a random or recovery key, `bits / 8` up
/// to 64 for a passphrase key). This file is on `scripts/reveal-allowlist.txt`: building and reading the layout
/// needs the bytes.
enum OperationMaterial: Sendable, CustomReflectable, CryptoStateValue {
    /// No secret (an operation that only removes entries, or one that ended).
    case empty
    /// New cross-signing keys (bootstrap).
    case crossSigning(CrossSigningSeeds)
    /// New cross-signing keys and the new secret-storage key N (reset).
    case reset(CrossSigningSeeds, SecretStorageKey)
    /// One secret-storage key: the new key (setup, change), the current default the user entered (change to
    /// the current default), or the key the user's input unlocked (adopt).
    case secretStorageKey(SecretStorageKey)
    /// A new backup private key and, when secret storage is set up, its default key entered by the user.
    case backup(PrivateKeyMaterial, SecretStorageAccess)

    /// The layout.
    var cryptoState: SecretBytes {
        var bytes: [UInt8] = []
        defer { bytes.replaceSubrange(bytes.indices, with: repeatElement(0, count: bytes.count)) }
        switch self {
        case .empty:
            bytes = [Tag.empty.rawValue]
        case .crossSigning(let seeds):
            bytes = [Tag.crossSigning.rawValue] + seeds.layout
        case .reset(let seeds, let key):
            bytes = [Tag.reset.rawValue] + seeds.layout + Self.layout(of: key)
        case .secretStorageKey(let key):
            bytes = [Tag.secretStorageKey.rawValue] + Self.layout(of: key)
        case .backup(let backupKey, .notEntered):
            bytes = [Tag.backup.rawValue] + backupKey.secret.withSecretBytes { $0 } + [0]
        case .backup(let backupKey, .key(let key)):
            bytes = [Tag.backup.rawValue] + backupKey.secret.withSecretBytes { $0 } + [1] + Self.layout(of: key)
        }
        return SecretBytes(bytes)
    }

    /// Reads the layout; any defect is a decoding error, never a default.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        var reader = MaterialReader(cryptoState.withSecretBytes { $0 })
        defer { reader.clear() }
        let tag = try reader.byte()
        switch Tag(rawValue: tag) {
        case .some(.empty):
            self = .empty
        case .some(.crossSigning):
            self = .crossSigning(try CrossSigningSeeds(reader: &reader))
        case .some(.reset):
            self = .reset(try CrossSigningSeeds(reader: &reader), try reader.secretStorageKey())
        case .some(.secretStorageKey):
            self = .secretStorageKey(try reader.secretStorageKey())
        case .some(.backup):
            let backupKey = try reader.privateKey()
            switch try reader.byte() {
            case 0: self = .backup(backupKey, .notEntered)
            case 1: self = .backup(backupKey, .key(try reader.secretStorageKey()))
            case let other: throw .invalidTag(other)
            }
        case nil:
            throw .invalidTag(tag)
        }
        try reader.finish()
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }

    /// A secret-storage key as its length byte and bytes.
    private static func layout(of key: SecretStorageKey) -> [UInt8] {
        key.secret.withSecretBytes { [UInt8(truncatingIfNeeded: $0.count)] + $0 }
    }

    /// The layout's tag byte.
    private enum Tag: UInt8 {
        /// `empty`.
        case empty = 0
        /// `crossSigning`.
        case crossSigning = 1
        /// `reset`.
        case reset = 2
        /// `secretStorageKey`.
        case secretStorageKey = 3
        /// `backup`.
        case backup = 4
    }
}

/// The three cross-signing private keys an operation generated, as Ed25519 seeds. Unloggable.
struct CrossSigningSeeds: Sendable, CustomReflectable {
    /// The master key's seed.
    let master: PrivateKeyMaterial
    /// The self-signing key's seed.
    let selfSigning: PrivateKeyMaterial
    /// The user-signing key's seed.
    let userSigning: PrivateKeyMaterial

    /// Seeds from their parts.
    init(master: PrivateKeyMaterial, selfSigning: PrivateKeyMaterial, userSigning: PrivateKeyMaterial) {
        self.master = master
        self.selfSigning = selfSigning
        self.userSigning = userSigning
    }

    /// Three fresh seeds from the system CSPRNG.
    static func generate() throws(PrivateKeyMaterialError) -> CrossSigningSeeds {
        var generator = SystemRandomNumberGenerator()
        return CrossSigningSeeds(
            master: try PrivateKeyMaterial(RandomBytes.secret(count: PrivateKeyMaterial.length, using: &generator)),
            selfSigning: try PrivateKeyMaterial(RandomBytes.secret(count: PrivateKeyMaterial.length, using: &generator)),
            userSigning: try PrivateKeyMaterial(RandomBytes.secret(count: PrivateKeyMaterial.length, using: &generator)))
    }

    /// The seed of `role`'s key.
    func seed(_ role: CrossSigningRole) -> PrivateKeyMaterial {
        switch role {
        case .master: master
        case .selfSigning: selfSigning
        case .userSigning: userSigning
        }
    }

    /// The three seeds concatenated.
    fileprivate var layout: [UInt8] {
        master.secret.withSecretBytes { $0 } + selfSigning.secret.withSecretBytes { $0 } + userSigning.secret.withSecretBytes { $0 }
    }

    /// Reads three seeds.
    fileprivate init(reader: inout MaterialReader) throws(CryptoStateDecodingError) {
        master = try reader.privateKey()
        selfSigning = try reader.privateKey()
        userSigning = try reader.privateKey()
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The private-key row of each cross-signing role.
extension CrossSigningRole {
    /// The `private_key` usage of the role.
    var privateKeyUsage: PrivateKeyUsage {
        switch self {
        case .master: .master
        case .selfSigning: .selfSigning
        case .userSigning: .userSigning
        }
    }

    /// The secret the role's private key is stored as.
    var secretName: SecretName {
        switch self {
        case .master: .crossSigningMaster
        case .selfSigning: .crossSigningSelfSigning
        case .userSigning: .crossSigningUserSigning
        }
    }
}

/// Whether an operation that writes the backup key to secret storage has the default key to write it under.
enum SecretStorageAccess: Sendable, CustomReflectable {
    /// Secret storage is not set up, or the user did not enter the key.
    case notEntered
    /// The default key the user entered.
    case key(SecretStorageKey)

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// Reads the material layout front to back.
private struct MaterialReader {
    /// The layout's bytes.
    private var bytes: [UInt8]
    /// The next unread position.
    private var position = 0

    /// A reader over `bytes`.
    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// One byte.
    mutating func byte() throws(CryptoStateDecodingError) -> UInt8 {
        guard position < bytes.count else {
            throw .truncated
        }
        defer { position += 1 }
        return bytes[position]
    }

    /// A 32-byte private key.
    mutating func privateKey() throws(CryptoStateDecodingError) -> PrivateKeyMaterial {
        let taken = try take(PrivateKeyMaterial.length)
        do {
            return try PrivateKeyMaterial(SecretBytes(taken))
        } catch {
            throw .truncated
        }
    }

    /// A length-prefixed secret-storage key.
    mutating func secretStorageKey() throws(CryptoStateDecodingError) -> SecretStorageKey {
        let length = Int(try byte())
        let taken = try take(length)
        do {
            return try SecretStorageKey(SecretBytes(taken))
        } catch {
            throw .truncated
        }
    }

    /// Refuses bytes after the layout.
    func finish() throws(CryptoStateDecodingError) {
        guard position == bytes.count else {
            throw .trailingBytes
        }
    }

    /// Zeroes the working copy.
    mutating func clear() {
        bytes.replaceSubrange(bytes.indices, with: repeatElement(0, count: bytes.count))
    }

    /// The next `count` bytes.
    private mutating func take(_ count: Int) throws(CryptoStateDecodingError) -> [UInt8] {
        guard count <= bytes.count - position else {
            throw .truncated
        }
        defer { position += count }
        return Array(bytes[position..<position + count])
    }
}
