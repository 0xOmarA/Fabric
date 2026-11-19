internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// `m.direct`: arrays per user key; other keys and invalid entries verbatim; adding to a missing key creates
/// `[room]` (DC 13.3). A user's value that is not an array cannot be changed without the user.
extension DirectPatch: DocumentRule {
    /// Added: the user's array lists the room. Removed: it does not (or the key is missing).
    func isApplied(in document: LatestDocument) -> Bool {
        switch (self, document.object.arrayMember(userKey)) {
        case (.add(_, let room), .present(let rooms)): rooms.containsString(room.rawValue)
        case (.add, .absent), (.add, .undecodable): false
        case (.remove(_, let room), .present(let rooms)): !rooms.containsString(room.rawValue)
        case (.remove, .absent): true
        case (.remove, .undecodable): false
        }
    }

    /// Appends or removes the one room.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        switch (self, object.arrayMember(userKey), policy) {
        case (.add(_, let room), .absent, _), (.add(_, let room), .undecodable, .replace):
            return .changed(object.setting(userKey, [room.jsonValue()]))
        case (.add(_, let room), .present(let rooms), _):
            return .changed(object.setting(userKey, .array(rooms + [room.jsonValue()])))
        case (.remove(_, let room), .present(let rooms), _):
            let remaining = rooms.removingString(room.rawValue)
            return .changed(object.setting(userKey, remaining.isEmpty ? nil : .array(remaining)))
        case (.remove, .undecodable, .replace):
            return .changed(object.setting(userKey, nil))
        case (.remove, .absent, _):
            return .unchanged
        case (.add, .undecodable, .waitForUser), (.remove, .undecodable, .waitForUser):
            return .entryUndecodable
        }
    }

    /// The user's key in the content.
    private var userKey: JSONKey {
        switch self {
        case .add(let user, _), .remove(let user, _): JSONKey(user.rawValue)
        }
    }
}

/// `m.ignored_user_list`: `ignored_users` object keys; unknown top-level keys kept (DC 13.3).
extension IgnorePatch: DocumentRule {
    /// Added: the user is a key of `ignored_users`. Removed: it is not.
    func isApplied(in document: LatestDocument) -> Bool {
        switch (self, document.object.objectMember(Self.listKey)) {
        case (.add(let user), .present(let users)): users.contains(JSONKey(user.rawValue))
        case (.add, .absent), (.add, .undecodable): false
        case (.remove(let user), .present(let users)): !users.contains(JSONKey(user.rawValue))
        case (.remove, .absent): true
        case (.remove, .undecodable): false
        }
    }

    /// Adds `{user: {}}` or removes the user's key. A user who is already listed keeps their object as it is: another
    /// client may have written members into it, and the pending overlay applies an add without asking `isApplied`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        switch (self, object.objectMember(Self.listKey), policy) {
        case (.add(let user), .present(let users), _):
            guard !users.contains(JSONKey(user.rawValue)) else {
                return .unchanged
            }
            return .changed(object.setting(Self.listKey, .object(users.setting(JSONKey(user.rawValue), .object(JSONObject())))))
        case (.add(let user), .absent, _), (.add(let user), .undecodable, .replace):
            return .changed(object.setting(Self.listKey, [JSONKey(user.rawValue): .object(JSONObject())]))
        case (.remove(let user), .present(let users), _):
            return .changed(object.setting(Self.listKey, .object(users.setting(JSONKey(user.rawValue), nil))))
        case (.remove, .undecodable, .replace):
            return .changed(object.setting(Self.listKey, .object(JSONObject())))
        case (.remove, .absent, _):
            return .unchanged
        case (.add, .undecodable, .waitForUser), (.remove, .undecodable, .waitForUser):
            return .entryUndecodable
        }
    }

    /// `ignored_users`.
    private static let listKey: JSONKey = "ignored_users"
}

/// `m.recent_emoji`: move to front, increment the total, cap at 100 (spec `recent_emoji.md`, DC 13.3);
/// entries Fabric does not understand are kept.
///
/// A use is not idempotent: merging always counts it. A read-back accepts the use when the emoji's total is at least
/// the total the use wrote, wherever the emoji stands: another client that moved something else to the front between
/// the write and the read-back does not make the use count again (2026-11-13, B17: a use counted twice and put back in
/// front of the other session's newer one). A use whose write landed although its response was lost may still count
/// twice; nothing else is lost.
extension RecentEmojiPatch: DocumentRule {
    /// The most entries the array keeps (spec recommendation).
    static let maximumEntries = 100

    /// Every use counts, so merging never finds it applied.
    func isApplied(in document: LatestDocument) -> Bool {
        false
    }

    /// The emoji is at the front: the check of a read-back that does not know what was written (sync's echo).
    func isEffectPresent(in document: LatestDocument) -> Bool {
        guard case .present(let entries) = document.object.arrayMember(Self.listKey), let first = entries.first else {
            return false
        }
        return isThisEmoji(first)
    }

    /// The emoji's total in the read-back is at least the total `written` gave it; without the write, the emoji is at
    /// the front.
    func isEffectPresent(in document: LatestDocument, written: SharedDocumentWrite?) -> Bool {
        guard case .content(let object)? = written, let wrote = total(in: object) else {
            return isEffectPresent(in: document)
        }
        guard let read = total(in: document.object) else {
            return false
        }
        return !(read < wrote)
    }

    /// This emoji's total in `object`'s list, when its entry conforms to the schema.
    private func total(in object: JSONObject) -> RecentEmojiTotal? {
        guard case .present(let entries) = object.arrayMember(Self.listKey),
            case .object(let entry)? = entries.first(where: isThisEmoji), case .present(let total) = Self.total(of: entry)
        else {
            return nil
        }
        return total
    }

    /// Moves the emoji to the front with its total incremented (`RecentEmojiTotal.incremented()`: an integral total
    /// counts on as integer text, a fractional one as its value plus one, and nothing reaches 2^53), dropping the
    /// elements that do not conform to the event schema as the specification asks (`conforms`); elements with an emoji
    /// Fabric does not recognise stay, and every element the use does not touch keeps its exact text. An element of this
    /// emoji that does not conform is dropped like any other, so the use starts a fresh entry with a total of 1 instead
    /// of waiting for the user. Only a `recent_emoji` that is not an array is an entry the merge cannot decode (C22).
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        let entries: [JSONValue]
        switch (object.arrayMember(Self.listKey), policy) {
        case (.present(let values), _): entries = values
        case (.absent, _), (.undecodable, .replace): entries = []
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        let kept = entries.filter(Self.conforms)
        let existing = kept.firstIndex(where: isThisEmoji)
        let previous: JSONObject? = existing.flatMap { index in
            guard case .object(let entry) = kept[index] else { return nil }
            return entry
        }
        let total: RecentEmojiTotal
        switch previous.map(Self.total(of:)) {
        case .some(.present(let count)): total = count.incremented()
        case .none, .some(.absent), .some(.undecodable): total = .once
        }
        let updated = (previous ?? JSONObject()).setting("emoji", .string(emoji.rawValue)).setting("total", total.jsonValue())
        let rest = existing.map { index in kept.enumerated().filter { $0.offset != index }.map(\.element) } ?? kept
        let capped = Array(([JSONValue.object(updated)] + rest).prefix(Self.maximumEntries))
        return .changed(object.setting(Self.listKey, .array(capped)))
    }

    /// Whether an array element conforms to the event schema (`recent_emoji.yaml`); the merge drops the others.
    private static func conforms(_ value: JSONValue) -> Bool {
        conformingEntry(value) != nil
    }

    /// An array element as the event schema (`recent_emoji.yaml`) allows it: an object whose `emoji` is a string and
    /// whose `total` is a JSON number that is non-negative and below 2^53 (`RecentEmojiTotal`: integer, fraction and
    /// exponent texts alike, 0 included), `nil` for any other element. The merge and the picker's orders
    /// (`RecentEmojiOrder`) share it, so the picker shows exactly the elements a rewrite keeps. Members the schema does
    /// not name do not matter.
    static func conformingEntry(_ value: JSONValue) -> FabricProtocol.RecentEmoji? {
        guard case .object(let entry) = value, case .present(let emoji) = entry.stringMember("emoji"), case .present(let total) = total(of: entry)
        else {
            return nil
        }
        return FabricProtocol.RecentEmoji(emoji: emoji, total: total)
    }

    /// The emoji.
    private var emoji: RecentEmoji {
        switch self {
        case .used(let emoji): emoji
        }
    }

    /// Whether an array element is this emoji's entry.
    private func isThisEmoji(_ value: JSONValue) -> Bool {
        guard case .object(let entry) = value, case .present(let text) = entry.stringMember("emoji") else {
            return false
        }
        return text.utf8.elementsEqual(emoji.rawValue.utf8)
    }

    /// An entry's total when it is a number the schema allows.
    private static func total(of entry: JSONObject) -> MemberShape<RecentEmojiTotal> {
        switch entry["total"] {
        case .none:
            return .absent
        case .some(.number(let number)):
            guard let total = try? RecentEmojiTotal(number) else {
                return .undecodable
            }
            return .present(total)
        case .some(.null), .some(.bool), .some(.string), .some(.array), .some(.object):
            return .undecodable
        }
    }

    /// `recent_emoji`.
    private static let listKey: JSONKey = "recent_emoji"
}

/// `m.invite_permission_config`: writes the spec's shape, unknown keys kept (DC 13.3).
extension InvitePermissionPatch: DocumentRule {
    /// Blocking: `default_action` is `"block"`. Allowing: there is no `default_action`.
    func isApplied(in document: LatestDocument) -> Bool {
        switch (action, document.object.stringMember(Self.actionKey)) {
        case (.block, .present(let text)): text == "block"
        case (.block, .absent), (.block, .undecodable): false
        case (.allow, .absent): true
        case (.allow, .present), (.allow, .undecodable): false
        }
    }

    /// Sets or removes `default_action`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        switch action {
        case .block: .changed(document.object.setting(Self.actionKey, "block"))
        case .allow: .changed(document.object.setting(Self.actionKey, nil))
        }
    }

    /// The action set.
    private var action: InviteDefaultAction {
        switch self {
        case .setDefaultAction(let action): action
        }
    }

    /// `default_action`.
    private static let actionKey: JSONKey = "default_action"
}

/// `m.image_pack.rooms`: nested objects kept (DC 13.3).
extension ImagePackRoomsPatch: DocumentRule {
    /// Enabled: `rooms[room][stateKey]` exists. Disabled: it does not.
    func isApplied(in document: LatestDocument) -> Bool {
        let packs: MemberShape<JSONObject> =
            switch document.object.objectMember(Self.roomsKey) {
            case .present(let rooms): rooms.objectMember(roomKey)
            case .absent: .absent
            case .undecodable: .undecodable
            }
        switch (self, packs) {
        case (.enable, .present(let packs)): return packs.contains(packKey)
        case (.enable, .absent), (.enable, .undecodable): return false
        case (.disable, .present(let packs)): return !packs.contains(packKey)
        case (.disable, .absent): return true
        case (.disable, .undecodable): return false
        }
    }

    /// Adds `{}` under the pack or removes it, dropping a room whose map empties.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        let rooms: JSONObject
        switch (object.objectMember(Self.roomsKey), policy) {
        case (.present(let value), _): rooms = value
        case (.absent, _), (.undecodable, .replace): rooms = JSONObject()
        case (.undecodable, .waitForUser): return .entryUndecodable
        }
        let packs: JSONObject
        switch (rooms.objectMember(roomKey), self, policy) {
        case (.present(let value), _, _): packs = value
        case (.absent, .disable, _): return .unchanged
        case (.absent, .enable, _), (.undecodable, _, .replace): packs = JSONObject()
        case (.undecodable, _, .waitForUser): return .entryUndecodable
        }
        let updated: JSONObject =
            switch self {
            case .enable: packs.contains(packKey) ? packs : packs.setting(packKey, .object(JSONObject()))
            case .disable: packs.setting(packKey, nil)
            }
        let newRooms = rooms.setting(roomKey, updated.members.isEmpty ? nil : .object(updated))
        return .changed(object.setting(Self.roomsKey, .object(newRooms)))
    }

    /// The room's key.
    private var roomKey: JSONKey {
        switch self {
        case .enable(let room, _), .disable(let room, _): JSONKey(room.rawValue)
        }
    }

    /// The pack's key.
    private var packKey: JSONKey {
        switch self {
        case .enable(_, let key), .disable(_, let key): JSONKey(key.rawValue)
        }
    }

    /// `rooms`.
    private static let roomsKey: JSONKey = "rooms"
}

/// `m.key_backup`: `enabled` as a boolean, unknown keys kept (EI 1.27, DC 13.3).
extension KeyBackupPatch: DocumentRule {
    /// `enabled` is the boolean wanted.
    func isApplied(in document: LatestDocument) -> Bool {
        document.object["enabled"] == .bool(preference.flag)
    }

    /// Writes `enabled`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        .changed(document.object.setting("enabled", .bool(preference.flag)))
    }

    /// The preference written.
    private var preference: BackupPreference {
        switch self {
        case .set(let preference): preference
        }
    }
}

/// `m.identity_server`: `base_url` set to the chosen URL text or `null`; every other member kept (DC 13.3).
extension IdentityServerPatch: DocumentRule {
    /// `base_url` already holds what the patch writes.
    func isApplied(in document: LatestDocument) -> Bool {
        document.object["base_url"] == wanted
    }

    /// Writes `base_url`.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        .changed(document.object.setting("base_url", wanted))
    }

    /// The `base_url` value of the patch.
    private var wanted: JSONValue {
        switch self {
        case .use(let server): server.jsonValue()
        case .disable: .null
        }
    }
}

/// `m.accepted_terms`: the URLs appended to `accepted` once each, the earlier ones and every other member kept; an
/// `accepted` that is not an array cannot be extended without the user (DC 13.3).
extension AcceptedTermsPatch: DocumentRule {
    /// Every URL of the patch is listed.
    func isApplied(in document: LatestDocument) -> Bool {
        switch document.object.arrayMember(Self.listKey) {
        case .present(let listed): urls.allSatisfy { listed.containsString($0) }
        case .absent: urls.isEmpty
        case .undecodable: false
        }
    }

    /// Appends the URLs not listed yet.
    func apply(to document: LatestDocument, policy: UndecodableEntryPolicy) -> ContentChange {
        let object = document.object
        switch (object.arrayMember(Self.listKey), policy) {
        case (.present(let listed), _):
            return .changed(object.setting(Self.listKey, .array(Self.appending(urls, to: listed))))
        case (.absent, _), (.undecodable, .replace):
            return .changed(object.setting(Self.listKey, .array(Self.appending(urls, to: []))))
        case (.undecodable, .waitForUser):
            return .entryUndecodable
        }
    }

    /// The URLs the patch accepts.
    private var urls: [String] {
        switch self {
        case .accept(let urls): urls
        }
    }

    /// `listed` with each of `urls` it lacks appended once, in order.
    private static func appending(_ urls: [String], to listed: [JSONValue]) -> [JSONValue] {
        urls.reduce(listed) { list, url in list.containsString(url) ? list : list + [.string(url)] }
    }

    /// The `accepted` member.
    private static let listKey: JSONKey = "accepted"
}
