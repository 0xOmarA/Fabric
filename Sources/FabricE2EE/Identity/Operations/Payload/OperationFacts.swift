internal import FabricCore
package import FabricAPI
package import FabricJSON
package import FabricProtocol

/// What an operation's earlier phases decided and froze (EI 1.28): later phases and every retry build their
/// requests from these, never from a fresh guess.
///
/// A member is `nil` until the phase that records it has run (its absence is certain: that phase has not
/// committed); the program's order guarantees that a phase reading a fact runs after the phase writing it, and
/// a missing fact is a Fabric bug the kind fails on (`localFault`).
struct OperationFacts: Sendable, Equatable, JSONCodable {
    /// The generated identity's public keys and its signed upload body (bootstrap, reset).
    var identity: GeneratedIdentity?
    /// The new secret-storage key's ID and description (reset, setup, change to a new key).
    var newKey: NewKeyFacts?
    /// The key every secret write of the operation goes under: N, or the current default the user entered.
    var target: SecretStorageKeyId?
    /// The default key the server named at step 1 (EI 1.28's O).
    var seenDefault: DefaultKeyName?
    /// Per secret, the key IDs other than N frozen at step 10 (or `resetBackup`'s check), never re-read.
    var staleSets: [SecretName: [SecretStorageKeyId]] = [:]
    /// Every secret-storage patch a program phase planned, in order, recorded when the phase is entered and so
    /// before any of its writes can leave: a superset of the patches that may have landed, including a write
    /// whose response was lost and which the operation went back to a check without confirming. Compensation
    /// undoes all of them (EI 1.28): the operations that compensate write only under the new key N they
    /// generated, which no one else uses, and every inverse checks the latest copy first (an entry under N, N's
    /// description as written, a default that still names N), so undoing a patch that never landed is a no-op.
    var planned: [SecretStoragePatch] = []
    /// Rounds of EI 1.28 step 10 that found a stale default written over ours (at most five).
    var switchRounds: Int64 = 0
    /// Writes of check-guarded patches that a read-back found overwritten, each sending the operation back to
    /// its check (at most five, DC 13.2's bound).
    var overwriteRounds: Int64 = 0
    /// Backup facts.
    var backup = BackupFacts()
    /// The end compensation leads to.
    var pendingEnd: IdentityOperationEnd?
    /// The reads of EI 1.28 step 3 that did not show the identity just uploaded. Absent in a payload encoded before the
    /// field existed, which reads as no such read yet.
    var publication = PublicationReads()
    /// The own master key the store held when step 3 first read the own keys, unpadded Base64, nil when it held none:
    /// a later read showing it has not caught up with the upload. Absent in a payload encoded before the field existed.
    var masterBefore: String?
    /// The entries of `m.megolm_backup.v1` as `carryDecision` read them, by key ID: the backup-key patches planned after
    /// it write only over these (`PatchPlanner`, the audit's S-3), and a patch that finds another entry sends the
    /// operation back to that check. Nil before the check, and in a payload encoded before the field existed, whose
    /// patches then expect nothing.
    var backupSeen: [SecretStorageKeyId: JSONValue]?
    /// The own device list's dirty generation when the check that reads the own keys was entered: that read's answer is
    /// not stored over one the device-list query applied later (`OwnKeysRecording`). Absent in a payload encoded before
    /// the field existed, whose read is then stored as before.
    var ownListGeneration: Int64?

    /// No facts yet.
    init() {}

    /// Decodes the JSON form.
    init(json: JSONView) throws(JSONDecodingError) {
        identity = try OperationJSON.optional(GeneratedIdentity.self, json, "identity")
        newKey = try OperationJSON.optional(NewKeyFacts.self, json, "newKey")
        target = try OperationJSON.optional(SecretStorageKeyId.self, json, "target")
        if let view = json["seenDefault"], !view.isNull {
            seenDefault = try view.elements().first.map { element throws(JSONDecodingError) in try DefaultKeyName(json: element) }
        }
        var stale: [SecretName: [SecretStorageKeyId]] = [:]
        for member in try json.member("staleSets").members() {
            stale[SecretName(wireValue: member.key.rawValue)] = try [SecretStorageKeyId](json: member.value)
        }
        staleSets = stale
        planned = try json.member("planned").elements().map { view throws(JSONDecodingError) in try SecretStoragePatch(json: view) }
        switchRounds = try json.decode(Int64.self, at: "switchRounds")
        overwriteRounds = try json.decode(Int64.self, at: "overwriteRounds")
        backup = try json.decode(BackupFacts.self, at: "backup")
        pendingEnd = try OperationJSON.optional(Int64.self, json, "pendingEnd").map { code throws(JSONDecodingError) in
            guard let end = IdentityOperationEnd(rawValue: code) else {
                throw OperationJSON.violation("pendingEnd")
            }
            return end
        }
        publication = try OperationJSON.optional(PublicationReads.self, json, "publication") ?? PublicationReads()
        masterBefore = try OperationJSON.optional(String.self, json, "masterBefore")
        ownListGeneration = try OperationJSON.optional(Int64.self, json, "ownListGeneration")
        if let view = json["backupSeen"], !view.isNull {
            var seen: [SecretStorageKeyId: JSONValue] = [:]
            for member in try view.members() {
                guard let id = try? SecretStorageKeyId(member.key.rawValue) else {
                    throw OperationJSON.violation("backupSeen")
                }
                seen[id] = try JSONValue(json: member.value)
            }
            backupSeen = seen
        }
    }

    /// Encodes the JSON form; the seen default is wrapped in an array so "not seen" and "seen: none" differ.
    func jsonValue() -> JSONValue {
        let stale = JSONObject(
            members: staleSets.sorted { $0.key.wireValue < $1.key.wireValue }.map {
                JSONObject.Member(key: JSONKey($0.key.wireValue), value: .array($0.value.map { $0.jsonValue() }))
            })
        return [
            "identity": identity?.jsonValue() ?? .null, "newKey": newKey?.jsonValue() ?? .null, "target": target?.jsonValue() ?? .null,
            "seenDefault": seenDefault.map { .array([$0.jsonValue()]) } ?? .null, "staleSets": .object(stale),
            "planned": .array(planned.map { $0.jsonValue() }), "switchRounds": .number(JSONNumber(switchRounds)),
            "overwriteRounds": .number(JSONNumber(overwriteRounds)),
            "backup": backup.jsonValue(), "pendingEnd": pendingEnd.map { .number(JSONNumber($0.rawValue)) } ?? .null,
            "publication": publication.jsonValue(), "masterBefore": masterBefore.map { .string($0) } ?? .null,
            "ownListGeneration": ownListGeneration.map { .number(JSONNumber($0)) } ?? .null,
            "backupSeen": backupSeen.map { seen in
                .object(JSONObject(members: seen.sorted { $0.key < $1.key }.map { JSONObject.Member(key: JSONKey($0.key.rawValue), value: $0.value) }))
            } ?? .null,
        ]
    }
}

/// A generated identity's public halves and the upload that publishes them.
struct GeneratedIdentity: Sendable, Equatable, JSONCodable {
    /// The master key, unpadded Base64.
    let master: String
    /// The self-signing key, unpadded Base64.
    let selfSigning: String
    /// The user-signing key, unpadded Base64.
    let userSigning: String
    /// The `POST /keys/device_signing/upload` body without `auth`.
    let upload: JSONObject

    /// An identity from its parts.
    init(master: String, selfSigning: String, userSigning: String, upload: JSONObject) {
        self.master = master
        self.selfSigning = selfSigning
        self.userSigning = userSigning
        self.upload = upload
    }

    /// Decodes `{master, self_signing, user_signing, upload}`.
    init(json: JSONView) throws(JSONDecodingError) {
        master = try json.decode(String.self, at: "master")
        selfSigning = try json.decode(String.self, at: "self_signing")
        userSigning = try json.decode(String.self, at: "user_signing")
        upload = try json.decode(JSONObject.self, at: "upload")
    }

    /// Encodes `{master, self_signing, user_signing, upload}`.
    func jsonValue() -> JSONValue {
        ["master": .string(master), "self_signing": .string(selfSigning), "user_signing": .string(userSigning), "upload": .object(upload)]
    }
}

/// A new secret-storage key's ID and the description written for it.
struct NewKeyFacts: Sendable, Equatable, JSONCodable {
    /// The key ID.
    let id: SecretStorageKeyId
    /// The `m.secret_storage.key.<id>` content.
    let description: JSONObject

    /// Facts from their parts.
    init(id: SecretStorageKeyId, description: JSONObject) {
        self.id = id
        self.description = description
    }

    /// Decodes `{id, description}`.
    init(json: JSONView) throws(JSONDecodingError) {
        id = try json.decode(SecretStorageKeyId.self, at: "id")
        description = try json.decode(JSONObject.self, at: "description")
    }

    /// Encodes `{id, description}`.
    func jsonValue() -> JSONValue {
        ["id": id.jsonValue(), "description": .object(description)]
    }
}

/// What the backup phases recorded.
struct BackupFacts: Sendable, Equatable, JSONCodable {
    /// The new backup key's public key, unpadded Base64 (enable, reset backup).
    var publicKey: String?
    /// The signed `auth_data` of the version to create.
    var authData: JSONObject?
    /// The version the server had before the operation created one (or replaced it).
    var before: VersionRead?
    /// The version this operation created.
    var created: BackupVersionID?
    /// The version that won after the create: ours, or a concurrent one.
    var winner: BackupWinner?
    /// Whether the held backup key opens the current version: EI 1.28 step 12's decision, and whether `addHeldSecrets`
    /// writes the backup key (`carry`) or removes its copies (`noVersion`).
    var carry: CarryDecision?
    /// The version whose `auth_data` the trust signature goes to.
    var signTarget: BackupVersionID?
    /// The stored sessions known to be in the version `resetBackup` replaces (uploaded to it or restored from it),
    /// counted when its keys-held check is entered.
    var heldInReplaced: Int64?
    /// The reads of `m.megolm_backup.v1` that found no copy of a concurrent winner's key under the entered default key
    /// (`enableBackup` step 6, EI 1.27): the winner writes its key only after its own read-back, so the loser looks
    /// again, at most `WinnerKeyWait.looks` times, before it ends `backupKeyUnavailable`. Absent in a payload encoded
    /// before the field existed, which reads as no look yet.
    var winnerKeyLooks: Int64 = 0

    /// No backup facts yet.
    init() {}

    /// Decodes the JSON form.
    init(json: JSONView) throws(JSONDecodingError) {
        publicKey = try OperationJSON.optional(String.self, json, "publicKey")
        authData = try OperationJSON.optional(JSONObject.self, json, "authData")
        if let view = json["before"], !view.isNull {
            before = try view.elements().first.map { element throws(JSONDecodingError) in try VersionRead(json: element) }
        }
        created = try OperationJSON.optional(BackupVersionID.self, json, "created")
        winner = try OperationJSON.optional(BackupWinner.self, json, "winner")
        carry = try OperationJSON.optional(CarryDecision.self, json, "carry")
        signTarget = try OperationJSON.optional(BackupVersionID.self, json, "signTarget")
        heldInReplaced = try OperationJSON.optional(Int64.self, json, "heldInReplaced")
        winnerKeyLooks = try OperationJSON.optional(Int64.self, json, "winnerKeyLooks") ?? 0
    }

    /// Encodes the JSON form; `before` is wrapped so "not read" and "read: none" differ.
    func jsonValue() -> JSONValue {
        [
            "publicKey": publicKey.map { .string($0) } ?? .null, "authData": authData.map { .object($0) } ?? .null,
            "before": before.map { .array([$0.jsonValue()]) } ?? .null, "created": created?.jsonValue() ?? .null,
            "winner": winner?.jsonValue() ?? .null, "carry": carry?.jsonValue() ?? .null, "signTarget": signTarget?.jsonValue() ?? .null,
            "heldInReplaced": heldInReplaced.map { .number(JSONNumber($0)) } ?? .null, "winnerKeyLooks": .number(JSONNumber(winnerKeyLooks)),
        ]
    }
}

/// Which version is current after a create.
enum BackupWinner: Sendable, Equatable, JSONCodable {
    /// The version this operation created.
    case ours(BackupVersionID)
    /// A version another device created; its key must come from secret storage.
    case theirs(ServerBackupVersion)
    /// A version that existed before the operation started (`enableBackup` adopts it).
    case existing(ServerBackupVersion)

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("ours", 2): self = .ours(try BackupVersionID(json: parts[1]))
        case ("theirs", 2): self = .theirs(try ServerBackupVersion(json: parts[1]))
        case ("existing", 2): self = .existing(try ServerBackupVersion(json: parts[1]))
        default: throw OperationJSON.violation("winner")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .ours(let version): ["ours", version.jsonValue()]
        case .theirs(let version): ["theirs", version.jsonValue()]
        case .existing(let version): ["existing", version.jsonValue()]
        }
    }
}

/// Whether the held backup key opens the current version. EI 1.28 step 12: what happens to the backup in a reset;
/// `setupRecovery` and `changeRecoveryKey` write the backup key only in (a) and remove its copies in (b).
enum CarryDecision: Sendable, Equatable, JSONCodable {
    /// (a) A version exists and the held backup key opens it: carry it forward under N and sign it.
    case carry(BackupVersionID)
    /// (b) No version exists: every copy in `m.megolm_backup.v1` (none opens a version) is removed.
    case noVersion
    /// (c) A version exists and no held key opens it: `m.megolm_backup.v1` stays as it is.
    case keyNotHeld

    /// Decodes the tagged form.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        switch (try parts.first?.string(), parts.count) {
        case ("carry", 2): self = .carry(try BackupVersionID(json: parts[1]))
        case ("noVersion", 1): self = .noVersion
        case ("keyNotHeld", 1): self = .keyNotHeld
        default: throw OperationJSON.violation("carry")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .carry(let version): ["carry", version.jsonValue()]
        case .noVersion: ["noVersion"]
        case .keyNotHeld: ["keyNotHeld"]
        }
    }
}
