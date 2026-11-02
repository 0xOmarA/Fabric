internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// `m.room.power_levels`: integers written as integers, untouched entries kept in their original
/// representation, version 12 creators never written into `users` (DC 13.3).
///
/// An absent power-levels document fails the precondition: the levels a room without one implies (the
/// creator at 100) are not in any document, and writing one from scratch would drop them.
struct PowerLevelRule: DocumentRule {
    /// The patch.
    let patch: PowerLevelPatch
    /// Creators no level may name.
    let creators: ElevatedCreators

    /// The level the patch sets is the level the document states (integers, integer strings and the
    /// spec's defaults read leniently); a level for an elevated creator never is, so it fails the precondition
    /// even where the default happens to equal it.
    func isApplied(in document: LatestDocument) -> Bool {
        guard case .present(let object) = document else {
            return false
        }
        switch patch {
        case .setUser(let user, let level):
            return !creators.contains(user)
                && Self.level(in: object, map: "users", key: JSONKey(user.rawValue), fallback: Self.level(of: object["users_default"]) ?? 0)
                    == level.value
        case .setEvent(let type, let level):
            return Self.level(in: object, map: "events", key: JSONKey(type.rawValue), fallback: nil) == level.value
        case .setDefault(let field, let level):
            return (object[JSONKey(field.rawValue)].map(Self.level(of:)) ?? field.specDefault) == level.value
        case .setNotification(let key, let level):
            let fallback: Int64? = key == .room ? 50 : nil
            return Self.level(in: object, map: "notifications", key: JSONKey(key.rawValue), fallback: fallback) == level.value
        }
    }

    /// Sets the one level.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        guard case .present(let object) = document else {
            return .preconditionFailed
        }
        switch patch {
        case .setUser(let user, let level):
            guard !creators.contains(user) else {
                return .preconditionFailed
            }
            return Self.setting(level, at: JSONKey(user.rawValue), inMap: "users", of: object, policy: policy)
        case .setEvent(let type, let level):
            return Self.setting(level, at: JSONKey(type.rawValue), inMap: "events", of: object, policy: policy)
        case .setDefault(let field, let level):
            return .changed(object.setting(JSONKey(field.rawValue), level.jsonValue()))
        case .setNotification(let key, let level):
            return Self.setting(level, at: JSONKey(key.rawValue), inMap: "notifications", of: object, policy: policy)
        }
    }

    /// `object` with `map[key] = level`; a map that is not an object waits for the user.
    private static func setting(
        _ level: PowerLevel, at key: JSONKey, inMap map: JSONKey, of object: JSONObject, policy: UndecodableEntryPolicy
    ) -> ContentChange {
        switch (object.objectMember(map), policy) {
        case (.present(let entries), _): .changed(object.setting(map, .object(entries.setting(key, level.jsonValue()))))
        case (.absent, _), (.undecodable, .replace): .changed(object.setting(map, [key: level.jsonValue()]))
        case (.undecodable, .waitForUser): .entryUndecodable
        }
    }

    /// The level of `map[key]`, `fallback` when the key is missing; `nil` when the map or the value does not
    /// decode.
    private static func level(in object: JSONObject, map: JSONKey, key: JSONKey, fallback: Int64?) -> Int64? {
        switch object.objectMember(map) {
        case .present(let entries): entries[key].map(level(of:)) ?? fallback
        case .absent: fallback
        case .undecodable: nil
        }
    }

    /// A level under the most lenient value rule, `nil` when it does not decode.
    private static func level(of value: JSONValue?) -> Int64? {
        guard let value, let view = try? JSONDocument.parse(value.encoded()).root else {
            return nil
        }
        return try? PowerLevelValueRule.integersStringsAndFloats.level(from: view)
    }
}

/// `m.room.pinned_events`: order preserved, unknown entries kept (DC 13.3).
extension PinnedPatch: DocumentRule {
    /// Pinned, unpinned, or in the asked position.
    func isApplied(in document: LatestDocument) -> Bool {
        let pins: [JSONValue]
        switch document.object.arrayMember(Self.listKey) {
        case .present(let values): pins = values
        case .absent: pins = []
        case .undecodable: return false
        }
        switch self {
        case .pin(let event):
            return pins.containsString(event.rawValue)
        case .unpin(let event):
            return !pins.containsString(event.rawValue)
        case .move(let event, .end):
            return pins.last == .string(event.rawValue)
        case .move(let event, .before(let target)):
            guard let index = pins.firstIndex(of: .string(event.rawValue)) else {
                return false
            }
            let next = pins.index(after: index)
            return pins.indices.contains(next) && pins[next] == .string(target.rawValue)
        }
    }

    /// Appends, removes or moves the event.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        let pins: [JSONValue]
        switch (object.arrayMember(Self.listKey), policy) {
        case (.present(let values), _): pins = values
        case (.absent, _), (.undecodable, .replace): pins = []
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        switch self {
        case .pin(let event):
            return .changed(object.setting(Self.listKey, .array(pins + [event.jsonValue()])))
        case .unpin(let event):
            return .changed(object.setting(Self.listKey, .array(pins.removingString(event.rawValue))))
        case .move(let event, let position):
            guard pins.containsString(event.rawValue) else {
                return .preconditionFailed
            }
            let others = pins.removingString(event.rawValue)
            switch position {
            case .end:
                return .changed(object.setting(Self.listKey, .array(others + [event.jsonValue()])))
            case .before(let target):
                guard let index = others.firstIndex(of: .string(target.rawValue)) else {
                    return .preconditionFailed
                }
                return .changed(object.setting(Self.listKey, .array(Array(others[..<index]) + [event.jsonValue()] + Array(others[index...]))))
            }
        }
    }

    /// `pinned`.
    private static let listKey: JSONKey = "pinned"
}

/// `m.room.server_acl`: lists de-duplicated by exact string (DC 13.3). A room without an ACL allows every
/// server (spec), so the first edit starts from `allow: ["*"]` rather than from a list that denies everyone.
extension ServerACLPatch: DocumentRule {
    /// Added: the list holds the pattern. Removed: it does not.
    func isApplied(in document: LatestDocument) -> Bool {
        let entries: [JSONValue]
        switch Self.base(of: document).arrayMember(JSONKey(list.rawValue)) {
        case .present(let values): entries = values
        case .absent: entries = []
        case .undecodable: return false
        }
        switch self {
        case .add(_, let pattern): return entries.containsString(pattern.rawValue)
        case .remove(_, let pattern): return !entries.containsString(pattern.rawValue)
        }
    }

    /// Adds or removes the pattern and de-duplicates the touched list.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = Self.base(of: document)
        let key = JSONKey(list.rawValue)
        let entries: [JSONValue]
        switch (object.arrayMember(key), policy) {
        case (.present(let values), _): entries = values
        case (.absent, _), (.undecodable, .replace): entries = []
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        let edited: [JSONValue] =
            switch self {
            case .add(_, let pattern): entries + [pattern.jsonValue()]
            case .remove(_, let pattern): entries.removingString(pattern.rawValue)
            }
        return .changed(object.setting(key, .array(Self.deduplicated(edited))))
    }

    /// The list the patch edits.
    private var list: ACLList {
        switch self {
        case .add(let list, _), .remove(let list, _): list
        }
    }

    /// The object to edit: the document's, or the open ACL a room without one has.
    private static func base(of document: LatestDocument) -> JSONObject {
        switch document {
        case .absent:
            JSONObject(members: [
                JSONObject.Member(key: "allow", value: ["*"]), JSONObject.Member(key: "allow_ip_literals", value: true),
                JSONObject.Member(key: "deny", value: []),
            ])
        case .present(let object): object
        }
    }

    /// The first copy of every string, every non-string kept in place.
    private static func deduplicated(_ values: [JSONValue]) -> [JSONValue] {
        values.enumerated().filter { offset, value in
            guard case .string = value else {
                return true
            }
            return values.firstIndex(of: value) == offset
        }.map(\.element)
    }
}

/// `m.space.child`: one document per child state key; removal writes empty content (DC 13.3).
extension SpaceChildPatch: DocumentRule {
    /// Set: `via`, `order` and `suggested` are as given. Removed: the content is absent or has no `via`.
    func isApplied(in document: LatestDocument) -> Bool {
        let object = document.object
        switch self {
        case .set(let fields):
            let suggested = object["suggested"] == .bool(true)
            return object["via"] == .array(fields.via.map { $0.jsonValue() }) && object["order"] == fields.order.map { JSONValue.string($0.rawValue) }
                && suggested == (fields.suggestion == .suggested)
        case .remove:
            return !object.contains("via")
        }
    }

    /// Writes the fields, or `{}`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        switch self {
        case .set(let fields):
            let suggested: JSONValue? =
                switch (fields.suggestion, document.object.contains("suggested")) {
                case (.suggested, _): .bool(true)
                case (.notSuggested, true): .bool(false)
                case (.notSuggested, false): nil
                }
            return .changed(
                document.object.setting("via", .array(fields.via.map { $0.jsonValue() })).setting("order", fields.order.map { JSONValue.string($0.rawValue) })
                    .setting("suggested", suggested))
        case .remove:
            return .changed(JSONObject())
        }
    }
}

/// `m.space.parent`: one document per parent state key in the child room; unknown keys kept; removal writes empty
/// content (DC 13.3).
extension SpaceParentPatch: DocumentRule {
    /// Set: `via` is as given and `canonical` is true exactly when asked. Removed: the content has no `via`.
    func isApplied(in document: LatestDocument) -> Bool {
        let object = document.object
        switch self {
        case .set(let fields):
            let canonical = object["canonical"] == .bool(true)
            return object["via"] == .array(fields.via.map { $0.jsonValue() }) && canonical == (fields.canonical == .canonical)
        case .remove:
            return !object.contains("via")
        }
    }

    /// Writes `via` and `canonical` (removing a `canonical` that is no longer true), or `{}`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        switch self {
        case .set(let fields):
            let canonical: JSONValue? = fields.canonical == .canonical ? .bool(true) : nil
            return .changed(document.object.setting("via", .array(fields.via.map { $0.jsonValue() })).setting("canonical", canonical))
        case .remove:
            return .changed(JSONObject())
        }
    }
}

/// `m.room.topic`: the plain topic and its `m.topic` plain-text representation; other keys kept.
extension TopicPatch: DocumentRule {
    /// The topic is the text.
    func isApplied(in document: LatestDocument) -> Bool {
        document.object["topic"] == .string(text)
    }

    /// Writes `topic` and `m.topic`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let representation: JSONValue = ["m.text": [["body": .string(text)]]]
        return .changed(document.object.setting("topic", .string(text)).setting("m.topic", representation))
    }

    /// The text set.
    private var text: String {
        switch self {
        case .set(let text): text
        }
    }
}

/// Room tags: per-tag `PUT`/`DELETE`; the read-back is `GET .../tags` (DC 13.3). The document object is
/// the `/tags` response, `{"tags": {...}}`.
extension TagPatch: DocumentRule {
    /// Added: the tag exists with the order given (none means no `order`). Removed: the tag is absent.
    func isApplied(in document: LatestDocument) -> Bool {
        let entry: MemberShape<JSONObject>
        switch document.object.objectMember(Self.tagsKey) {
        case .present(let tags): entry = tags.objectMember(tagKey)
        case .absent: entry = .absent
        case .undecodable: return false
        }
        switch (self, entry) {
        case (.add(_, let order), .present(let object)): return order.map { $0.jsonValue().isSameValue(as: object["order"]) } ?? (object["order"] == nil)
        case (.add, .absent), (.add, .undecodable), (.remove, .undecodable): return false
        case (.remove, .absent): return true
        case (.remove, .present): return false
        }
    }

    /// Sets or removes the tag's entry.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        let tags: JSONObject
        switch (object.objectMember(Self.tagsKey), policy) {
        case (.present(let value), _): tags = value
        case (.absent, _), (.undecodable, .replace): tags = JSONObject()
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        switch (self, tags.objectMember(tagKey), policy) {
        case (.add(_, let order), .present(let entry), _):
            return .changed(object.setting(Self.tagsKey, .object(tags.setting(tagKey, .object(entry.setting("order", order?.jsonValue()))))))
        case (.add(_, let order), .absent, _), (.add(_, let order), .undecodable, .replace):
            return .changed(object.setting(Self.tagsKey, .object(tags.setting(tagKey, .object(JSONObject().setting("order", order?.jsonValue()))))))
        case (.add, .undecodable, .waitForUser):
            return .entryUndecodable
        case (.remove, .absent, _):
            return .unchanged
        case (.remove, .present, _), (.remove, .undecodable, _):
            return .changed(object.setting(Self.tagsKey, .object(tags.setting(tagKey, nil))))
        }
    }

    /// The per-tag request: the tag's whole new entry, or a delete.
    func write(for changed: JSONObject) -> SharedDocumentWrite {
        switch self {
        case .add(let tag, _):
            guard case .present(let tags) = changed.objectMember(Self.tagsKey), case .present(let entry) = tags.objectMember(tagKey) else {
                return .tag(.put(tag, JSONObject()))
            }
            return .tag(.put(tag, entry))
        case .remove(let tag):
            return .tag(.delete(tag))
        }
    }

    /// The tag's key.
    private var tagKey: JSONKey {
        switch self {
        case .add(let tag, _), .remove(let tag): JSONKey(tag.wireValue)
        }
    }

    /// `tags`.
    private static let tagsKey: JSONKey = "tags"
}
