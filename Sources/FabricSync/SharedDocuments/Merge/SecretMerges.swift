internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// `m.secret_storage.key.<id>`: `describeKey` is create-only, `clearKey` writes `{}` only over what this
/// operation wrote (DC 13.3, EI 1.25).
extension SecretStorageKeyPatch: DocumentRule {
    /// Described: the latest copy is the description. Cleared: it is absent or `{}`.
    func isApplied(in document: LatestDocument) -> Bool {
        switch self {
        case .describeKey(let description): document.holds(description)
        case .clearKey: document.isAbsentOrEmpty
        }
    }

    /// Writes the description into an absent or cleared ID, or `{}` over the operation's own description.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        switch (self, document.isAbsentOrEmpty, policy) {
        case (.describeKey(let description), true, _), (.describeKey(let description), false, .replace):
            return .changed(description)
        case (.describeKey, false, .waitForUser):
            return .entryUndecodable
        case (.clearKey, true, _):
            return .unchanged
        case (.clearKey(let written), false, _):
            return document.holds(written) ? .changed(JSONObject()) : .preconditionFailed
        }
    }
}

/// Secret documents: only the named entries of `encrypted` change; every other key ID and unknown field is
/// kept verbatim (DC 13.3, attacks R2-NOTIFICATIONS-07, R2-NOTIFICATIONS-08).
extension SecretPatch: DocumentRule {
    /// The added copy is stored under its key ID and none of the removed key IDs has an entry.
    func isApplied(in document: LatestDocument) -> Bool {
        let entries: JSONObject
        switch document.object.objectMember(Self.mapKey) {
        case .present(let map): entries = map
        case .absent: entries = JSONObject()
        case .undecodable: return false
        }
        let added = addition.map { JSONValue.object($0.encrypted).isSameValue(as: entries[$0.keyID.objectKey]) } ?? true
        return added && removals.allSatisfy { !entries.contains($0.objectKey) }
    }

    /// Overwrites the added key ID's entry and removes the removed ones, once every expected entry holds one of its
    /// acceptable values; otherwise the precondition fails and nothing is written.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        let entries: JSONObject
        switch (object.objectMember(Self.mapKey), policy) {
        case (.present(let map), _): entries = map
        case (.absent, _), (.undecodable, .replace): entries = JSONObject()
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        guard expected.allSatisfy({ Self.holds($0, in: entries) }) else {
            return .preconditionFailed
        }
        let withAddition = addition.map { entries.setting($0.keyID.objectKey, .object($0.encrypted)) } ?? entries
        let edited = removals.reduce(withAddition) { map, keyID in map.setting(keyID.objectKey, nil) }
        guard addition != nil || document != .absent else {
            return .unchanged
        }
        return .changed(object.setting(Self.mapKey, .object(edited)))
    }

    /// Whether `entries` holds one of the expectation's acceptable values under its key ID.
    private static func holds(_ expectation: ExpectedSecretEntry, in entries: JSONObject) -> Bool {
        let current = entries[expectation.keyID.objectKey]
        return expectation.acceptable.contains { acceptable in
            switch (acceptable, current) {
            case (.none, .none): true
            case (.some(let value), .some(let present)): value.isSameValue(as: present)
            case (.none, .some), (.some, .none): false
            }
        }
    }

    /// `encrypted`.
    private static let mapKey: JSONKey = "encrypted"
}

/// `m.secret_storage.default_key`: the unconditional and the compare-and-set switch (DC 13.3).
extension DefaultKeyPatch: DocumentRule {
    /// The latest copy names the target.
    func isApplied(in document: LatestDocument) -> Bool {
        guard case .key(let latest) = Self.named(in: document) else {
            return false
        }
        return latest.utf8.elementsEqual(target.rawValue.utf8)
    }

    /// Writes `key`; the compare-and-set form only over the expected value.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let written = ContentChange.changed(document.object.setting("key", target.jsonValue()))
        switch (self, Self.named(in: document)) {
        case (.switchDefault, _):
            return written
        case (.compareAndSwitch(.none, _), .none):
            return written
        case (.compareAndSwitch(.key(let expected), _), .key(let latest)):
            return latest.utf8.elementsEqual(expected.rawValue.utf8) ? written : .preconditionFailed
        case (.compareAndSwitch(.none, _), .key), (.compareAndSwitch(.none, _), .undecodable),
            (.compareAndSwitch(.key, _), .none), (.compareAndSwitch(.key, _), .undecodable):
            return .preconditionFailed
        }
    }

    /// What the latest copy names.
    private static func named(in document: LatestDocument) -> NamedDefault {
        switch document.object.stringMember("key") {
        case .absent: .none
        case .present(let key): .key(key)
        case .undecodable: .undecodable
        }
    }
}

/// The default key a latest copy names.
private enum NamedDefault {
    /// Absent, or without `key`.
    case none
    /// A key ID.
    case key(String)
    /// `key` is not a string.
    case undecodable
}

/// One device's entry in `app.fabric.rollback_markers` (`RollbackMarkerDocument`): `patch` applies to that entry
/// alone, every other device's entry and every other member is kept, and a map that is not an object fails the
/// precondition, since writing over it would drop entries this build cannot read.
struct MarkerEntryRule: DocumentRule {
    /// The device whose entry this is.
    let device: DeviceId
    /// The edit of that entry.
    let patch: RollbackMarkerPatch

    /// The entry names this store at exactly this watermark, in version 1.
    func isApplied(in document: LatestDocument) -> Bool {
        guard case .present(let marker) = RollbackMarkerDocument.entry(of: device.rawValue, in: document.object) else {
            return false
        }
        return patch.isApplied(in: .present(marker))
    }

    /// Writes the entry over an absent one or this store's lower one.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let entry: LatestDocument
        switch RollbackMarkerDocument.entry(of: device.rawValue, in: document.object) {
        case .absent: entry = .absent
        case .present(let marker): entry = .present(marker)
        case .undecodable: return .preconditionFailed
        }
        switch patch.apply(to: entry, policy: policy) {
        case .changed(let marker):
            return RollbackMarkerDocument.setting(marker, for: device.rawValue, in: document.object).map(ContentChange.changed) ?? .preconditionFailed
        case .unchanged, .entryUndecodable, .preconditionFailed:
            return .preconditionFailed
        }
    }
}

/// An older build's `app.fabric.rollback_marker.<device_id>`: emptied to `{}`, the nearest the spec has to deleting
/// account data. An absent or empty document is already retired.
struct RetiredMarkerRule: DocumentRule {
    /// Absent or `{}`.
    func isApplied(in document: LatestDocument) -> Bool {
        document.isAbsentOrEmpty
    }

    /// `{}`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        .changed(JSONObject())
    }
}

/// One marker, `{store_id, watermark, v: 1}`: the precondition lives in the patch (EI 1.7, DC 13.3).
extension RollbackMarkerPatch {
    /// The marker names this store at exactly this watermark, in version 1.
    func isApplied(in document: LatestDocument) -> Bool {
        guard case .marker(let store, let watermark, let version) = Self.marker(in: document) else {
            return false
        }
        return store.utf8.elementsEqual(storeID.rawValue.utf8) && watermark == self.watermark.value && version == 1
    }

    /// Writes `{store_id, watermark, v: 1}` over an absent marker or this store's lower one.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let written = ContentChange.changed(
            document.object.setting("store_id", storeID.jsonValue()).setting("watermark", watermark.jsonValue()).setting("v", 1))
        switch Self.marker(in: document) {
        case .none:
            return written
        case .marker(let store, let latest, _):
            return store.utf8.elementsEqual(storeID.rawValue.utf8) && latest <= watermark.value ? written : .preconditionFailed
        case .undecodable:
            return .preconditionFailed
        }
    }

    /// The store the patch names.
    private var storeID: MarkerStoreID {
        switch self {
        case .advanceMarker(let store, _): store
        }
    }

    /// The watermark the patch writes.
    private var watermark: MarkerWatermark {
        switch self {
        case .advanceMarker(_, let watermark): watermark
        }
    }

    /// The marker a latest copy states.
    private static func marker(in document: LatestDocument) -> StatedMarker {
        guard !document.isAbsentOrEmpty else {
            return .none
        }
        let object = document.object
        guard case .present(let store) = object.stringMember("store_id"), case .some(.number(let watermark)) = object["watermark"],
            let value = try? watermark.int64(), case .some(.number(let version)) = object["v"], let versionValue = try? version.int64()
        else {
            return .undecodable
        }
        return .marker(store: store, watermark: value, version: versionValue)
    }
}

/// The marker a latest copy states.
private enum StatedMarker {
    /// Absent or `{}`.
    case none
    /// A marker.
    case marker(store: String, watermark: Int64, version: Int64)
    /// Something that is not a marker.
    case undecodable
}
