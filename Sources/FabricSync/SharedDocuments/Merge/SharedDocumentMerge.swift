package import FabricJSON
internal import FabricWork

/// DC 13.2's `merge` and the effect check of `verify`, pure functions over the latest copy, used by
/// `sync.sharedDocumentEdit` and by EI's identity-operation kind, which runs the editor's sub-steps under its
/// own `resumption` (EI 1.28).
///
/// The base is decoded leniently per entry: a patch changes only the entries it names and keeps every
/// unknown key and malformed entry verbatim; a patch that must change an entry it cannot decode waits for the
/// user; a patch whose precondition does not hold ends with the latest copy and no write.
///
/// ```swift
/// switch SharedDocumentMerge.merge(edit, onto: latest, policy: .waitForUser) {
/// case .write(let request): try await editor.put(request, to: edit.key, trace: trace)
/// case .alreadyApplied: break
/// case .needsAttention, .preconditionFailed: ...
/// }
/// ```
package enum SharedDocumentMerge {
    /// Merges `edit` into `latest`.
    package static func merge(
        _ edit: KeyedDocumentEdit, onto latest: LatestDocument, policy: UndecodableEntryPolicy
    ) -> DocumentMergeOutcome {
        let rule = edit.edit.rule
        guard !rule.isApplied(in: latest) else {
            return .alreadyApplied
        }
        switch rule.apply(to: latest, policy: policy) {
        case .changed(let object): return .write(rule.write(for: object))
        case .unchanged: return .alreadyApplied
        case .entryUndecodable: return .needsAttention(edit.key)
        case .preconditionFailed: return .preconditionFailed(latest)
        }
    }

    /// Whether `latest` shows the effect of `edit`, independently of other concurrent changes (DC 13.2
    /// `verify`): what a read-back after the write decides success by.
    package static func isEffectPresent(_ edit: KeyedDocumentEdit, in latest: LatestDocument) -> Bool {
        edit.edit.rule.isEffectPresent(in: latest)
    }

    /// Whether `latest`, read back after `written` was put, shows the effect of `edit` (DC 13.2 `verify`): a rule that
    /// is not idempotent compares what it wrote with what is there, so another client's change to the same document
    /// between the write and the read-back is not taken for a lost write.
    package static func isEffectPresent(_ edit: KeyedDocumentEdit, in latest: LatestDocument, written: SharedDocumentWrite?) -> Bool {
        edit.edit.rule.isEffectPresent(in: latest, written: written)
    }

    /// The document as the user will see it once `pending` lands: each pending edit applied to `synced` in
    /// order, skipping those that would wait for the user or fail their precondition (DC 13.2 pending overlay,
    /// C50).
    package static func overlay(_ pending: [SharedDocumentEdit], onto synced: LatestDocument) -> LatestDocument {
        pending.reduce(synced) { document, edit in
            switch edit.rule.apply(to: document, policy: .waitForUser) {
            case .changed(let object): .present(object)
            case .unchanged, .entryUndecodable, .preconditionFailed: document
            }
        }
    }
}

/// The merge rule of one document's patch (DC 13.3).
protocol DocumentRule: Sendable {
    /// Whether the latest copy already holds what the patch would write, so merging writes nothing.
    func isApplied(in document: LatestDocument) -> Bool
    /// Whether a read-back shows the patch's effect.
    func isEffectPresent(in document: LatestDocument) -> Bool
    /// Whether a read-back after `written` shows the patch's effect.
    func isEffectPresent(in document: LatestDocument, written: SharedDocumentWrite?) -> Bool
    /// The document's object with the patch applied.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange
    /// The request that writes `changed`.
    func write(for changed: JSONObject) -> SharedDocumentWrite
}

extension DocumentRule {
    /// For idempotent patches the read-back checks what merging checks.
    func isEffectPresent(in document: LatestDocument) -> Bool {
        isApplied(in: document)
    }

    /// For most patches what was written does not change the check.
    func isEffectPresent(in document: LatestDocument, written: SharedDocumentWrite?) -> Bool {
        isEffectPresent(in: document)
    }

    /// A whole-content `PUT`.
    func write(for changed: JSONObject) -> SharedDocumentWrite {
        .content(changed)
    }
}

/// What applying a patch to a document's object did.
enum ContentChange: Sendable, Equatable {
    /// The object after the patch.
    case changed(JSONObject)
    /// The patch changes nothing.
    case unchanged
    /// An entry the patch must change does not decode.
    case entryUndecodable
    /// The patch's precondition does not hold.
    case preconditionFailed
}

/// The shape of one member of a document, read leniently.
enum MemberShape<Value> {
    /// The key is missing.
    case absent
    /// The member has the expected type.
    case present(Value)
    /// The member has another type.
    case undecodable
}

/// Lenient member reads and in-place edits of document objects.
extension JSONObject {
    /// The object under `key`.
    func objectMember(_ key: JSONKey) -> MemberShape<JSONObject> {
        switch self[key] {
        case .none: .absent
        case .some(.object(let object)): .present(object)
        case .some(.null), .some(.bool), .some(.number), .some(.string), .some(.array): .undecodable
        }
    }

    /// The array under `key`.
    func arrayMember(_ key: JSONKey) -> MemberShape<[JSONValue]> {
        switch self[key] {
        case .none: .absent
        case .some(.array(let values)): .present(values)
        case .some(.null), .some(.bool), .some(.number), .some(.string), .some(.object): .undecodable
        }
    }

    /// The string under `key`.
    func stringMember(_ key: JSONKey) -> MemberShape<String> {
        switch self[key] {
        case .none: .absent
        case .some(.string(let text)): .present(text)
        case .some(.null), .some(.bool), .some(.number), .some(.array), .some(.object): .undecodable
        }
    }

    /// This object with `value` under `key` (`nil` removes the key).
    func setting(_ key: JSONKey, _ value: JSONValue?) -> JSONObject {
        var copy = self
        copy[key] = value
        return copy
    }

    /// Whether `key` is present.
    func contains(_ key: JSONKey) -> Bool {
        self[key] != nil
    }
}

/// Value equality of JSON as a server returns it: object members compared by key whatever their order (the
/// last occurrence of a duplicated key, as lookups read it), numbers by value. A homeserver stores account
/// data and state as values and may re-serialise them with other key order or number spelling, so a read-back
/// of what Fabric wrote must compare equal to it.
extension JSONValue {
    /// Whether `self` and `other` are the same JSON value.
    func isSameValue(as other: JSONValue) -> Bool {
        switch (self, other) {
        case (.object(let left), .object(let right)):
            return left.isSameValue(as: right)
        case (.array(let left), .array(let right)):
            return left.count == right.count && zip(left, right).allSatisfy { $0.isSameValue(as: $1) }
        case (.number(let left), .number(let right)):
            return left == right || left.double() == right.double()
        case (.null, _), (.bool, _), (.string, _), (.number, _), (.array, _), (.object, _):
            return self == other
        }
    }

    /// Whether `self` is the same JSON value as `other`, which may be absent.
    func isSameValue(as other: JSONValue?) -> Bool {
        other.map(isSameValue(as:)) ?? false
    }
}

/// Value equality of objects (`JSONValue.isSameValue(as:)`).
extension JSONObject {
    /// Whether both objects have the same keys with the same values.
    func isSameValue(as other: JSONObject) -> Bool {
        let keys = Set(self.keys)
        return keys == Set(other.keys) && keys.allSatisfy { key in self[key].map { $0.isSameValue(as: other[key]) } ?? false }
    }
}

/// Value equality of latest copies.
extension LatestDocument {
    /// Whether the copy is present with the same value as `object`.
    func holds(_ object: JSONObject) -> Bool {
        switch self {
        case .absent: false
        case .present(let present): present.isSameValue(as: object)
        }
    }
}

/// Byte-exact string membership of JSON arrays.
extension Array where Element == JSONValue {
    /// Whether an element is the string `text`.
    func containsString(_ text: String) -> Bool {
        contains(.string(text))
    }

    /// The array without any element equal to the string `text`.
    func removingString(_ text: String) -> [JSONValue] {
        filter { $0 != .string(text) }
    }
}

/// The edit's merge rule.
extension SharedDocumentEdit {
    /// The rule that merges this edit's patch into its document.
    var rule: any DocumentRule {
        switch self {
        case .direct(let patch): patch
        case .ignoredUsers(let patch): patch
        case .recentEmoji(let patch): patch
        case .invitePermission(let patch): patch
        case .imagePackRooms(let patch): patch
        case .keyBackup(let patch): patch
        case .secretStorageKey(_, let patch): patch
        case .secret(_, let patch): patch
        case .defaultKey(let patch): patch
        case .rollbackMarker(let device, let patch): MarkerEntryRule(device: device, patch: patch)
        case .retiredRollbackMarker: RetiredMarkerRule()
        case .powerLevels(_, let patch, let creators): PowerLevelRule(patch: patch, creators: creators)
        case .pinnedEvents(_, let patch): patch
        case .imagePack(_, _, let patch): patch
        case .serverACL(_, let patch, let guarding): ServerACLRule(patch: patch, guarding: guarding)
        case .canonicalAlias(_, let patch): patch
        case .spaceChild(_, _, let patch): patch
        case .spaceParent(_, _, let patch): patch
        case .topic(_, let patch): patch
        case .pushRule(let target, let patch): PushRuleRule(target: target, patch: patch)
        case .roomTags(_, let patch): patch
        case .identityServer(let patch): patch
        case .acceptedTerms(let patch): patch
        case .activityLines(let patch): patch.rule
        case .roomActivityLines(_, let patch): patch.rule
        }
    }
}
