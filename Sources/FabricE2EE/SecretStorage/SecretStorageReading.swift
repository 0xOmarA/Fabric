internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Reads secret storage's account data from DC's `account_data` table (EI 1.25: "EI reads them through a
/// reader snapshot"), the synced copies the configuration verdict and the recovery check judge.
///
/// Writes never use these copies: every write fetches the latest server copy first (DC 13.2, C22). A row whose
/// bytes do not parse as a JSON object reads as content that decodes to nothing (an undecodable pointer,
/// description or map), which the verdict reports instead of guessing.
///
/// ```swift
/// let contents = try SecretStorageReading.contents(in: snapshot)
/// let preference = try SecretStorageReading.backupPreference(in: snapshot)
/// ```
package enum SecretStorageReading {
    /// The default pointer, the held secrets' maps and every description they refer to.
    package static func contents<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> SecretStorageContents
    {
        let pointer: DefaultKeyRead =
            switch try stored(SecretStorageDocument.defaultKey.eventType, in: source) {
            case .absent: .none
            case .object(let object): DefaultKeyRead(content: object)
            case .malformed: .undecodable
            }
        var secrets: [SecretName: SecretEntries] = [:]
        for secret in SecretName.held {
            switch try stored(secret.wireValue, in: source) {
            case .absent: break
            case .object(let object): secrets[secret] = SecretEntries(content: object)
            case .malformed: secrets[secret] = SecretEntries(entries: [:])
            }
        }
        let partial = SecretStorageContents(defaultKey: pointer, descriptions: [:], secrets: secrets)
        var descriptions: [SecretStorageKeyId: KeyDescriptionRead] = [:]
        for id in partial.referencedKeyIds.sorted() {
            descriptions[id] =
                switch try stored(SecretStorageDocument.keyDescription(id).eventType, in: source) {
                case .absent: .absent
                case .object(let object): KeyDescriptionRead(content: object)
                case .malformed: .undecodable
                }
        }
        return SecretStorageContents(defaultKey: pointer, descriptions: descriptions, secrets: secrets)
    }

    /// `m.key_backup` as synced: absent (never set), enabled or disabled; anything else reads as unset.
    package static func backupPreference<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> BackupPreferenceRead
    {
        guard case .object(let object) = try stored(SecretStorageDocument.keyBackup.eventType, in: source) else {
            return .unset
        }
        switch object["enabled"] {
        case .some(.bool(true)): return .enabled
        case .some(.bool(false)): return .disabled
        default: return .unset
        }
    }

    /// One global account-data document as the store holds it.
    static func stored<Source: CryptoStateSource & ~Copyable>(_ type: String, in source: borrowing Source) throws(StoreFailure)
        -> StoredDocument
    {
        guard let bytes = try source.query(GlobalAccountDataRead.ofType, type).first else {
            return .absent
        }
        guard let document = try? JSONDocument.parse(bytes), case .object(let object) = try? document.root.value() else {
            return .malformed
        }
        return .object(object)
    }
}

/// One synced account-data document; equal copies hold equal content, so a wait can tell when sync changed one.
enum StoredDocument: Sendable, Equatable {
    /// The store holds no such document.
    case absent
    /// Its content object.
    case object(JSONObject)
    /// Its bytes are not a JSON object.
    case malformed
}

/// `m.key_backup` as synced (EI 1.27, S8).
package enum BackupPreferenceRead: Sendable, Equatable {
    /// Never written.
    case unset
    /// `{"enabled": true}`.
    case enabled
    /// `{"enabled": false}`.
    case disabled
}

/// Reads one global account-data document's content (DC's `account_data`, scope 1).
private enum GlobalAccountDataRead: StoreQuery {
    /// By type.
    case ofType

    /// The event type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `e2ee`, reading DC's table.
    var module: SchemaModuleID { .e2ee }
}
