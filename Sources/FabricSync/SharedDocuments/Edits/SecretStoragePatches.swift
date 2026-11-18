package import FabricCore
package import FabricJSON

/// An edit of `m.secret_storage.key.<id>` (EI 1.25, DC 13.3). Each operation has its inverse
/// (`describeKey` ↔ `clearKey`), which an identity operation's compensation runs (EI 1.28).
package enum SecretStorageKeyPatch: Sendable, Hashable, JSONCodable {
    /// Create-only: writes the description when the document is absent or `{}`; a latest copy equal to it
    /// succeeds without a write, and a different description under the ID waits for the user
    /// (`documentNeedsAttention`).
    case describeKey(JSONObject)
    /// Writes `{}` only while the latest copy equals what this operation wrote (the description given); a
    /// latest copy that is already `{}` or absent succeeds without a write, anything else fails the
    /// precondition.
    case clearKey(written: JSONObject)

    /// Decodes `["describeKey" | "clearKey", object]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "secretStorageKeyPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("describeKey", 1): self = .describeKey(try JSONObject(json: tagged.parts[0]))
        case ("clearKey", 1): self = .clearKey(written: try JSONObject(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .describeKey(let description): ["describeKey", .object(description)]
        case .clearKey(let written): ["clearKey", .object(written)]
        }
    }
}

/// An edit of a secret's document (`m.cross_signing.*`, `m.megolm_backup.v1`, any other secret): touches
/// only the named entries of its `encrypted` map and keeps every other key ID and unknown field verbatim,
/// never a whole-document replace (DC 13.3, attacks R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08).
///
/// `addEncryption` and `removeEncryption` may combine in one patch (EI 1.28 step 12, EI 1.27 `resetBackup`
/// step 4); the key ID added is never among those removed, and a patch always does something.
///
/// A patch may also expect entries (`expected`): each named key ID must hold one of the values given (an absent entry
/// is `nil`) in the latest copy, or the patch fails its precondition and writes nothing. EI writes the backup key with
/// the entries its decision read, so a key another device wrote since is never overwritten or removed (the audit's
/// S-3); a patch without expectations merges as before.
///
/// ```swift
/// let patch = try SecretPatch(addition: SecretCopy(keyID: newKey, encrypted: ciphertext), removals: staleSet)
/// ```
package struct SecretPatch: Sendable, Hashable, JSONCodable {
    /// The copy written (overwriting only that key ID's entry).
    package let addition: SecretCopy?
    /// The key IDs whose entries are removed, in byte order.
    package let removals: [SecretStorageKeyID]
    /// The entries the latest copy must hold for the patch to write, in key ID order; empty for none.
    package let expected: [ExpectedSecretEntry]

    /// A patch adding `addition` and removing `removals`, only over entries as `expected` names them; refuses a patch
    /// that does nothing or removes the key ID it adds.
    package init(addition: SecretCopy?, removals: Set<SecretStorageKeyID>, expected: [ExpectedSecretEntry] = []) throws(DocumentValueError) {
        guard addition != nil || !removals.isEmpty else {
            throw .contradictory(.secretPatch)
        }
        if let addition, removals.contains(addition.keyID) {
            throw .contradictory(.secretPatch)
        }
        self.addition = addition
        self.removals = removals.sorted()
        self.expected = expected.sorted { $0.keyID < $1.keyID }
    }

    /// `addEncryption(keyID, ciphertext)` alone.
    package static func addEncryption(_ copy: SecretCopy) -> SecretPatch {
        SecretPatch(validatedAddition: copy, removals: [])
    }

    /// Decodes `{add: copy | null, remove: [keyID]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let addition = try json["add"].flatMap { view throws(JSONDecodingError) in
            view.isNull ? nil : try SecretCopy(json: view)
        }
        let removals = try json.decode([SecretStorageKeyID].self, at: "remove")
        let expected = try json["expect"].map { view throws(JSONDecodingError) in
            try view.elements().map { element throws(JSONDecodingError) in try ExpectedSecretEntry(json: element) }
        } ?? []
        do {
            try self.init(addition: addition, removals: Set(removals), expected: expected)
        } catch {
            throw TaggedJSON.violation(error.valueName)
        }
    }

    /// Wraps parts known to be valid.
    private init(validatedAddition: SecretCopy, removals: [SecretStorageKeyID]) {
        addition = validatedAddition
        self.removals = removals
        expected = []
    }

    /// Encodes `{add: copy | null, remove: [keyID]}`, with `expect` only when the patch expects entries, so a patch
    /// without expectations encodes as it did before they existed.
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
}

/// An entry a `SecretPatch` expects: the latest copy's entry under `keyID` is one of `acceptable` (`nil` for no entry).
package struct ExpectedSecretEntry: Sendable, Hashable, JSONCodable {
    /// The key ID.
    package let keyID: SecretStorageKeyID
    /// The values the entry may hold; `nil` stands for no entry.
    package let acceptable: [JSONValue?]

    /// An expectation from its parts.
    package init(keyID: SecretStorageKeyID, acceptable: [JSONValue?]) {
        self.keyID = keyID
        self.acceptable = acceptable
    }

    /// Decodes `{key, any: [entry | null]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        keyID = try json.decode(SecretStorageKeyID.self, at: "key")
        // `JSONValue` takes `nil` as its own null literal, so the absent case is spelled out: a bare `nil` in a ternary
        // read back an absent entry as the JSON value null, which no entry ever holds.
        acceptable = try json.member("any").elements().map { view throws(JSONDecodingError) -> JSONValue? in
            guard !view.isNull else {
                return Optional<JSONValue>.none
            }
            return try JSONValue(json: view)
        }
    }

    /// Encodes `{key, any: [entry | null]}`.
    package func jsonValue() -> JSONValue {
        ["key": keyID.jsonValue(), "any": .array(acceptable.map { $0 ?? .null })]
    }
}

/// One encrypted copy of a secret: the object (`iv`, `ciphertext`, `mac`, and anything else the encrypter
/// wrote) stored under a key ID in the secret's `encrypted` map.
package struct SecretCopy: Sendable, Hashable, JSONCodable {
    /// The key the secret is encrypted under.
    package let keyID: SecretStorageKeyID
    /// The encrypted object, written as given.
    package let encrypted: JSONObject

    /// A copy from its parts.
    package init(keyID: SecretStorageKeyID, encrypted: JSONObject) {
        self.keyID = keyID
        self.encrypted = encrypted
    }

    /// Decodes `{key, encrypted}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        keyID = try json.decode(SecretStorageKeyID.self, at: "key")
        encrypted = try json.decode(JSONObject.self, at: "encrypted")
    }

    /// Encodes `{key, encrypted}`.
    package func jsonValue() -> JSONValue {
        ["key": keyID.jsonValue(), "encrypted": .object(encrypted)]
    }
}

/// An edit of `m.secret_storage.default_key` (EI 1.25, 1.28; DC 13.3).
package enum DefaultKeyPatch: Sendable, Hashable, JSONCodable {
    /// Writes `to`; a latest copy already naming `to` succeeds without a write.
    case switchDefault(to: SecretStorageKeyID)
    /// Compare-and-set: writes `to` only when the latest copy names `expected`; a latest copy naming `to`
    /// succeeds without a write, anything else fails the precondition with the latest copy.
    case compareAndSwitch(expected: ExpectedDefaultKey, to: SecretStorageKeyID)

    /// Decodes `["switchDefault", to]` or `["compareAndSwitch", expected, to]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "defaultKeyPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("switchDefault", 1):
            self = .switchDefault(to: try SecretStorageKeyID(json: tagged.parts[0]))
        case ("compareAndSwitch", 2):
            self = .compareAndSwitch(
                expected: try ExpectedDefaultKey(json: tagged.parts[0]), to: try SecretStorageKeyID(json: tagged.parts[1]))
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .switchDefault(let to): ["switchDefault", to.jsonValue()]
        case .compareAndSwitch(let expected, let to): ["compareAndSwitch", expected.jsonValue(), to.jsonValue()]
        }
    }

    /// The key ID the patch makes the default.
    var target: SecretStorageKeyID {
        switch self {
        case .switchDefault(let to), .compareAndSwitch(_, let to): to
        }
    }
}

/// What a compare-and-set default switch expects the latest copy to name.
package enum ExpectedDefaultKey: Sendable, Hashable, JSONCodable {
    /// The document is absent or has no `key` (EI 1.28 `setupRecovery`).
    case none
    /// The document names this key.
    case key(SecretStorageKeyID)

    /// Decodes `null` or a key ID string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = json.isNull ? .none : .key(try SecretStorageKeyID(json: json))
    }

    /// Encodes `null` or the key ID.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: .null
        case .key(let id): id.jsonValue()
        }
    }
}

/// An edit of one device's marker, its entry in `app.fabric.rollback_markers` (EI 1.7, DC 13.3).
package enum RollbackMarkerPatch: Sendable, Hashable, JSONCodable {
    /// Precondition: the latest marker is absent, or names the same store with a watermark no greater than
    /// `watermark`; then writes `{store_id, watermark, v: 1}`, keeping unknown fields. Anything else fails the
    /// precondition, which EI maps to a store retirement.
    case advanceMarker(MarkerStoreID, MarkerWatermark)

    /// Decodes `["advanceMarker", storeId, watermark]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "rollbackMarkerPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("advanceMarker", 2):
            self = .advanceMarker(try MarkerStoreID(json: tagged.parts[0]), try MarkerWatermark(json: tagged.parts[1]))
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes `["advanceMarker", storeId, watermark]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .advanceMarker(let store, let watermark): ["advanceMarker", store.jsonValue(), watermark.jsonValue()]
        }
    }
}

/// The custody watermark a rollback marker states (EI 1.7): a `CustodyWatermark` that fits the JSON integer
/// the marker's `watermark` member is written as.
package struct MarkerWatermark: Sendable, Hashable, Comparable, JSONCodable {
    /// The watermark as written.
    package let value: Int64

    /// The marker form of `watermark`; refuses one beyond `Int64.max`, which no store reaches because the
    /// store keeps it in an SQLite integer.
    package init(_ watermark: CustodyWatermark) throws(DocumentValueError) {
        guard let value = Int64(exactly: watermark.value) else {
            throw .outOfRange(.markerWatermark)
        }
        self.value = value
    }

    /// Decodes a non-negative JSON integer.
    package init(json: JSONView) throws(JSONDecodingError) {
        let value = try json.int64()
        guard value >= 0 else {
            throw TaggedJSON.violation(DocumentValueKind.markerWatermark.rawValue)
        }
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The watermark as a JSON integer.
    package func jsonValue() -> JSONValue { .number(JSONNumber(value)) }
}
