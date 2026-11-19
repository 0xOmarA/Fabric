package import FabricJSON
package import FabricProtocol

/// The typed secret-storage patches of EI 1.25 (DC 13.3), as EI's identity operations name them: the only way
/// EI writes secret storage, never a whole-document replace, so a concurrent writer's entries under other key
/// IDs and every unknown field survive (attack R2-NOTIFICATIONS-07).
///
/// Every patch has a typed inverse (`inverse`), which is what an operation's compensation runs (EI 1.28):
/// `addEncryption` ↔ `removeEncryption`, `describeKey` ↔ `clearKey`, `switchDefault(expected: a, to: b)` ↔
/// `switchDefault(expected: b, to: a)`. Because each patch touches only entries the operation added, the
/// inverse undoes exactly that, whatever another device wrote meanwhile.
///
/// FabricRuntime maps each case onto DC's own patch type (`SecretStorageKeyPatch`, `SecretPatch`,
/// `DefaultKeyPatch`, `KeyBackupPatch`) in its `SecretStorageEditing` conformance, so the merge rule lives in
/// DC alone.
///
/// ```swift
/// let add = SecretStoragePatch.secret(.crossSigningMaster, SecretEntryChange(addition: copy, removals: []))
/// let undo = add.inverse     // removes exactly the entry under copy.keyId
/// ```
package enum SecretStoragePatch: Sendable, Hashable, JSONCodable {
    /// Create-only description of a new key (`describeKey(id)`).
    case describeKey(SecretStorageKeyId, JSONObject)
    /// Clears a key description, only while it is still the one this operation wrote (`clearKey(id)`).
    case clearKey(SecretStorageKeyId, written: JSONObject)
    /// `addEncryption` and/or `removeEncryption` on one secret's `encrypted` map.
    case secret(SecretName, SecretEntryChange)
    /// The default-key pointer, unconditional or compare-and-set (`switchDefault`).
    case defaultKey(DefaultKeySwitch)
    /// `m.key_backup`'s `enabled` flag, other members kept.
    case keyBackup(BackupPreferenceValue)

    /// The document the patch edits.
    package var document: SecretStorageDocument {
        switch self {
        case .describeKey(let id, _), .clearKey(let id, _): .keyDescription(id)
        case .secret(let name, _): .secret(name)
        case .defaultKey: .defaultKey
        case .keyBackup: .keyBackup
        }
    }

    /// The patch that undoes this one's entries, when it has one: `m.key_backup` is a preference the user
    /// sets and is never compensated.
    package var inverse: SecretStoragePatch? {
        switch self {
        case .describeKey(let id, let description): .clearKey(id, written: description)
        case .clearKey(let id, let written): .describeKey(id, written)
        case .secret(let name, let change): change.inverse.map { .secret(name, $0) }
        case .defaultKey(let change): change.inverse.map { .defaultKey($0) }
        case .keyBackup: nil
        }
    }

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw Self.violation
        }
        switch (try head.string(), parts.count) {
        case ("describeKey", 3): self = .describeKey(try SecretStorageKeyId(json: parts[1]), try JSONObject(json: parts[2]))
        case ("clearKey", 3): self = .clearKey(try SecretStorageKeyId(json: parts[1]), written: try JSONObject(json: parts[2]))
        case ("secret", 3): self = .secret(try SecretName(json: parts[1]), try SecretEntryChange(json: parts[2]))
        case ("defaultKey", 2): self = .defaultKey(try DefaultKeySwitch(json: parts[1]))
        case ("keyBackup", 2): self = .keyBackup(try BackupPreferenceValue(json: parts[1]))
        default: throw Self.violation
        }
    }

    /// Encodes `[tag, parts...]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .describeKey(let id, let description): ["describeKey", id.jsonValue(), .object(description)]
        case .clearKey(let id, let written): ["clearKey", id.jsonValue(), .object(written)]
        case .secret(let name, let change): ["secret", .string(name.wireValue), change.jsonValue()]
        case .defaultKey(let change): ["defaultKey", change.jsonValue()]
        case .keyBackup(let value): ["keyBackup", value.jsonValue()]
        }
    }

    /// The failure of a stored patch this build cannot read.
    private static var violation: JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.patch")))
    }
}

/// `addEncryption` and `removeEncryption` on one secret, possibly together in one patch (EI 1.28 step 12, EI
/// 1.27 `resetBackup` step 4): the added key ID is never among the removed ones, and a change always does
/// something. A change may expect entries (`expected`): it writes only while each holds a value given, so the backup
/// key is written over the entries the operation's decision read and never over a key another device wrote since
/// (the audit's S-3; `PatchPlanner`).
package struct SecretEntryChange: Sendable, Hashable, JSONCodable {
    /// The copy written, overwriting only that key ID's entry.
    package let addition: SecretEntryCopy?
    /// The key IDs whose entries are removed, in byte order.
    package let removals: [SecretStorageKeyId]
    /// The entries the latest copy must hold for the change to write, in key ID order; empty for none.
    package let expected: [SecretEntryExpectation]

    /// A change adding `addition` and removing `removals`; refuses one that does nothing or removes what it adds.
    package init(addition: SecretEntryCopy?, removals: Set<SecretStorageKeyId>) throws(SecretPatchError) {
        guard addition != nil || !removals.isEmpty else {
            throw .empty
        }
        if let addition, removals.contains(addition.keyId) {
            throw .removesItsAddition
        }
        self.addition = addition
        self.removals = removals.sorted()
        expected = []
    }

    /// `addEncryption(copy)` alone.
    package static func adding(_ copy: SecretEntryCopy) -> SecretEntryChange {
        SecretEntryChange(validatedAddition: copy, removals: [])
    }

    /// This change, writing only while the latest copy holds `expectations` (replacing any it had).
    package func expecting(_ expectations: [SecretEntryExpectation]) -> SecretEntryChange {
        SecretEntryChange(validatedAddition: addition, removals: removals, expected: expectations.sorted { $0.keyId < $1.keyId })
    }

    /// The inverse: the added entry removed (the removed entries cannot be restored, so a change that only
    /// removes has none).
    var inverse: SecretEntryChange? {
        addition.map { SecretEntryChange(validatedAddition: nil, removals: [$0.keyId]) }
    }

    /// Decodes `{add: copy | null, remove: [keyId]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let addition = try json["add"].flatMap { view throws(JSONDecodingError) in view.isNull ? nil : try SecretEntryCopy(json: view) }
        let removals = try json.decode([SecretStorageKeyId].self, at: "remove")
        let expected = try json["expect"].map { view throws(JSONDecodingError) in
            try view.elements().map { element throws(JSONDecodingError) in try SecretEntryExpectation(json: element) }
        } ?? []
        do {
            try self.init(addition: addition, removals: Set(removals))
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.entryChange")))
        }
        self = self.expecting(expected)
    }

    /// Encodes `{add: copy | null, remove: [keyId]}`, with `expect` only when the change expects entries, so a change
    /// without expectations (every one a payload written before they existed holds) encodes as it did.
    package func jsonValue() -> JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "add", value: addition?.jsonValue() ?? .null),
            JSONObject.Member(key: "remove", value: .array(removals.map { $0.jsonValue() })),
        ]
        if !expected.isEmpty {
            members.append(JSONObject.Member(key: "expect", value: .array(expected.map { $0.jsonValue() })))
        }
        return .object(JSONObject(members: members))
    }

    /// Wraps parts known to be valid.
    private init(validatedAddition: SecretEntryCopy?, removals: [SecretStorageKeyId], expected: [SecretEntryExpectation] = []) {
        addition = validatedAddition
        self.removals = removals
        self.expected = expected
    }
}

/// An entry a `SecretEntryChange` expects in a secret's `encrypted` map: the entry under `keyId` is one of `acceptable`
/// (`nil` for no entry).
package struct SecretEntryExpectation: Sendable, Hashable, JSONCodable {
    /// The key ID.
    package let keyId: SecretStorageKeyId
    /// The values the entry may hold; `nil` stands for no entry.
    package let acceptable: [JSONValue?]

    /// An expectation from its parts.
    package init(keyId: SecretStorageKeyId, acceptable: [JSONValue?]) {
        self.keyId = keyId
        self.acceptable = acceptable
    }

    /// Decodes `{key, any: [entry | null]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        keyId = try json.decode(SecretStorageKeyId.self, at: "key")
        acceptable = try json.member("any").elements().map { view throws(JSONDecodingError) -> JSONValue? in
            guard !view.isNull else {
                return Optional<JSONValue>.none
            }
            return try JSONValue(json: view)
        }
    }

    /// Encodes `{key, any: [entry | null]}`.
    package func jsonValue() -> JSONValue {
        ["key": keyId.jsonValue(), "any": .array(acceptable.map { $0 ?? .null })]
    }
}

/// One encrypted copy of a secret: the object (`iv`, `ciphertext`, `mac`) stored under a key ID in the secret's
/// `encrypted` map.
package struct SecretEntryCopy: Sendable, Hashable, JSONCodable {
    /// The key the secret is encrypted under.
    package let keyId: SecretStorageKeyId
    /// The encrypted object, written as given.
    package let encrypted: JSONObject

    /// A copy from its parts.
    package init(keyId: SecretStorageKeyId, encrypted: JSONObject) {
        self.keyId = keyId
        self.encrypted = encrypted
    }

    /// Decodes `{key, encrypted}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        keyId = try json.decode(SecretStorageKeyId.self, at: "key")
        encrypted = try json.decode(JSONObject.self, at: "encrypted")
    }

    /// Encodes `{key, encrypted}`.
    package func jsonValue() -> JSONValue {
        ["key": keyId.jsonValue(), "encrypted": .object(encrypted)]
    }
}

/// An edit of `m.secret_storage.default_key` (EI 1.25, 1.28).
package enum DefaultKeySwitch: Sendable, Hashable, JSONCodable {
    /// Writes `to` whatever the latest copy names (EI 1.28 step 9).
    case unconditional(to: SecretStorageKeyId)
    /// Writes `to` only when the latest copy names `expected`; a copy already naming `to` succeeds without a
    /// write, anything else fails the precondition.
    case compareAndSet(expected: DefaultKeyName, to: SecretStorageKeyId)

    /// The key the switch makes the default.
    package var target: SecretStorageKeyId {
        switch self {
        case .unconditional(let to), .compareAndSet(_, let to): to
        }
    }

    /// The inverse compare-and-set: back to what was expected, only while the default is still ours. An
    /// unconditional switch records no expectation and a switch from no default cannot write "no default", so
    /// neither has one (EI 1.28 compensation then leaves the pointer alone).
    var inverse: DefaultKeySwitch? {
        switch self {
        case .unconditional: nil
        case .compareAndSet(.none, _): nil
        case .compareAndSet(.key(let previous), let to): .compareAndSet(expected: .key(to), to: previous)
        }
    }

    /// Decodes `["unconditional", to]` or `["compareAndSet", expected, to]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.defaultSwitch")))
        }
        switch (try head.string(), parts.count) {
        case ("unconditional", 2): self = .unconditional(to: try SecretStorageKeyId(json: parts[1]))
        case ("compareAndSet", 3):
            self = .compareAndSet(expected: try DefaultKeyName(json: parts[1]), to: try SecretStorageKeyId(json: parts[2]))
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.defaultSwitch")))
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .unconditional(let to): ["unconditional", to.jsonValue()]
        case .compareAndSet(let expected, let to): ["compareAndSet", expected.jsonValue(), to.jsonValue()]
        }
    }
}

/// What the default-key pointer names: no key (absent or without `key`), or one key.
package enum DefaultKeyName: Sendable, Hashable, JSONCodable {
    /// No default key.
    case none
    /// This key.
    case key(SecretStorageKeyId)

    /// Decodes `null` or a key ID string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = json.isNull ? .none : .key(try SecretStorageKeyId(json: json))
    }

    /// Encodes `null` or the key ID.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: .null
        case .key(let id): id.jsonValue()
        }
    }
}

/// The value written into `m.key_backup`'s `enabled` member (EI 1.27, S8).
package enum BackupPreferenceValue: Sendable, Hashable, JSONCodable {
    /// `{"enabled": true}`.
    case enabled
    /// `{"enabled": false}`.
    case disabled

    /// Decodes `"enabled"` or `"disabled"`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "enabled": self = .enabled
        case "disabled": self = .disabled
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.secretStorage.backupPreference")))
        }
    }

    /// Encodes the value's name.
    package func jsonValue() -> JSONValue {
        switch self {
        case .enabled: "enabled"
        case .disabled: "disabled"
        }
    }
}

/// Why a secret entry change was refused.
package enum SecretPatchError: Error, Sendable, Equatable {
    /// It neither adds nor removes anything.
    case empty
    /// It removes the key ID it adds.
    case removesItsAddition
}
