package import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The backup version the account's configuration is judged against (EI 1.26, 1.27): what `backup_state`
/// says, read without depending on how the backup jobs (W8.3) encode their own columns.
///
/// Only the columns whose codes EI 1.5 fixes are read (`version`, `read_state`, `auth_data`, `generation`);
/// the trust is evaluated here again from the auth data and the held keys, so the verdict and the backup jobs
/// can never disagree about which inputs make a version trusted.
///
/// ```swift
/// switch try BackupVersionReading.current(in: snapshot) {
/// case .known(let version): judge(version.authData)
/// case .notRead, .absent: break
/// }
/// ```
package enum BackupVersionReading {
    /// The version `backup_state` records.
    package static func current<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> HeldBackupVersionRead {
        guard let row = try source.query(BackupStateRead.current, NoBindings()).first else {
            return .notRead
        }
        switch row.readState {
        case 1:
            return .notRead
        case 3:
            return .absent
        case 4:
            guard let text = row.version, let version = try? BackupVersionID(text) else {
                throw .corruptRow(RowLocation(module: .e2ee, column: "backup_state.version", defect: .outOfRange))
            }
            return .unusable(version)
        case 2:
            guard let text = row.version, let bytes = row.authData, let version = try? BackupVersionID(text),
                let document = try? JSONDocument.parse(bytes), let authData = try? BackupAuthData(json: document.root)
            else {
                throw .corruptRow(RowLocation(module: .e2ee, column: "backup_state.auth_data", defect: .outOfRange))
            }
            return .known(HeldBackupVersion(version: version, authData: authData, generation: row.generation))
        default:
            throw .corruptRow(RowLocation(module: .e2ee, column: "backup_state.read_state", defect: .outOfRange))
        }
    }
}

/// What `backup_state` says about the server's backup.
package enum HeldBackupVersionRead: Sendable, Equatable {
    /// Never read yet.
    case notRead
    /// The server has no backup.
    case absent
    /// The server's current version, whose `auth_data` Fabric cannot read.
    case unusable(BackupVersionID)
    /// The current version.
    case known(HeldBackupVersion)
}

/// A backup version as last read.
package struct HeldBackupVersion: Sendable, Equatable {
    /// The version.
    package let version: BackupVersionID
    /// Its auth data as received.
    package let authData: BackupAuthData
    /// The upload generation (`generation + 1` when the version uploaded to changes).
    package let generation: Int64

    /// A version from its parts.
    package init(version: BackupVersionID, authData: BackupAuthData, generation: Int64) {
        self.version = version
        self.authData = authData
        self.generation = generation
    }
}

/// Whether Fabric may trust a backup version (EI 1.27 `BackupTrust`), as the configuration verdict evaluates it.
package enum BackupVersionStanding: Sendable, Equatable {
    /// Signed by the account's master key, which this device trusts.
    case signedByMaster
    /// Signed by an own device this Mac trusts (`OwnTrustedDevices`).
    case signedByVerifiedOwnDevice
    /// Its public key matches the backup private key this device holds.
    case keyMatchesHeldKey
    /// None of these; signatures from unknown or deleted devices are ignored, not "invalid".
    case untrusted
}

/// Evaluates a version's standing from its auth data, the own identity and the held backup key.
enum BackupStandingEvaluation {
    /// The standing of `authData` for `own`'s account.
    static func standing<Source: TrustSource & ~Copyable>(
        of authData: BackupAuthData, own: OwnDevice, heldBackupKey: HeldKey, in source: borrowing Source
    ) throws(StoreFailure) -> BackupVersionStanding {
        guard let signed = try? authData.signedBytes() else {
            return heldMatches(authData, heldBackupKey) ? .keyMatchesHeldKey : .untrusted
        }
        if case .trusted(let master) = try TrustGraph.ownMaster(of: own, in: source),
            verifies(authData, signer: KeyID(algorithm: .ed25519, identifier: master.base64), key: master, user: own.user, over: signed)
        {
            return .signedByMaster
        }
        if case .interned(let nid) = try source.lookup(own.user) {
            for device in try DeviceStore.devices(of: nid, in: source) {
                guard verifies(authData, signer: KeyID(algorithm: .ed25519, identifier: device.id.rawValue), key: device.ed25519, user: own.user, over: signed),
                    case .trusted = try OwnTrustedDevices.standing(of: device, owner: own, in: source)
                else {
                    continue
                }
                return .signedByVerifiedOwnDevice
            }
        }
        return heldMatches(authData, heldBackupKey) ? .keyMatchesHeldKey : .untrusted
    }

    /// Whether `authData` carries a valid signature by `key` under `signer`.
    private static func verifies(_ authData: BackupAuthData, signer: KeyID, key: Ed25519PublicKey, user: UserId, over bytes: [UInt8]) -> Bool {
        guard let text = authData.signatures?.signature(by: user, key: signer), let signature = try? Ed25519Signature(base64: text) else {
            return false
        }
        return key.verifies(signature, over: bytes) == .valid
    }

    /// Whether the held backup key derives the version's public key.
    static func heldMatches(_ authData: BackupAuthData, _ held: HeldKey) -> Bool {
        guard case .held(let publicKey) = held, let published = try? Curve25519PublicKey(base64: authData.publicKey) else {
            return false
        }
        return published.bytes == publicKey
    }
}

/// Whether this device holds one private key, with the public key derived from it.
package enum HeldKey: Sendable, Equatable {
    /// Held; the derived public key's bytes.
    case held([UInt8])
    /// Not held.
    case notHeld
}

/// One `backup_state` row's columns whose codes EI 1.5 fixes.
private struct BackupStateRow: SQLRowDecodable, Sendable {
    /// `version`.
    let version: String?
    /// `read_state`: 1 neverRead, 2 known, 3 confirmedAbsent, 4 unusable.
    let readState: Int64
    /// `auth_data`.
    let authData: [UInt8]?
    /// `generation`.
    let generation: Int64

    /// Decodes `version, read_state, auth_data, generation`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        version = try row.optionalText(0)
        readState = try row.int64(1)
        authData = try row.optionalBlob(2)
        generation = try row.int64(3)
    }
}

/// Reads the backup state.
private enum BackupStateRead: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = BackupStateRow

    /// The SQL.
    var sql: StaticString { "SELECT version, read_state, auth_data, generation FROM backup_state WHERE id = 1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
