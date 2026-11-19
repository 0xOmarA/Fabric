package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricWork

/// One typed edit of one shared server document (DC 13.2, 13.3): the document and its patch together, so a
/// patch can only be applied to the document it was written for. Never a whole value.
///
/// ```swift
/// let edit = try KeyedDocumentEdit(.direct(.add(bob, room)))
/// let command = try Command(EditSharedDocumentCommand(edit), lane: edit.lane, origin: .ui)
/// ```
package enum SharedDocumentEdit: Sendable, Hashable, JSONCodable {
    /// `m.direct`.
    case direct(DirectPatch)
    /// `m.ignored_user_list`.
    case ignoredUsers(IgnorePatch)
    /// `m.recent_emoji`.
    case recentEmoji(RecentEmojiPatch)
    /// `m.invite_permission_config`.
    case invitePermission(InvitePermissionPatch)
    /// `m.image_pack.rooms`.
    case imagePackRooms(ImagePackRoomsPatch)
    /// `m.key_backup`.
    case keyBackup(KeyBackupPatch)
    /// `m.secret_storage.key.<id>`.
    case secretStorageKey(SecretStorageKeyID, SecretStorageKeyPatch)
    /// A secret's document (`m.cross_signing.master`, `m.megolm_backup.v1`, ...).
    case secret(SecretName, SecretPatch)
    /// `m.secret_storage.default_key`.
    case defaultKey(DefaultKeyPatch)
    /// The device's entry in `app.fabric.rollback_markers`, the one document holding every device's marker
    /// (`RollbackMarkerDocument`).
    case rollbackMarker(DeviceId, RollbackMarkerPatch)
    /// `app.fabric.rollback_marker.<device_id>`, an older build's per-device marker, emptied to `{}`.
    case retiredRollbackMarker(DeviceId)
    /// `m.room.power_levels` of a room, with the creators whose power no level can change.
    case powerLevels(RoomId, PowerLevelPatch, ElevatedCreators)
    /// `m.room.pinned_events` of a room.
    case pinnedEvents(RoomId, PinnedPatch)
    /// The `m.room.image_pack` event of a room under a state key: one image pack.
    case imagePack(RoomId, StateKey, ImagePackPatch)
    /// `m.room.server_acl` of a room, refused when its result would shut out the server the guard keeps (DC 13.3).
    case serverACL(RoomId, ServerACLPatch, ServerACLGuard)
    /// `m.room.canonical_alias` of a room.
    case canonicalAlias(RoomId, CanonicalAliasPatch)
    /// The `m.space.child` event of `child` in `space`.
    case spaceChild(space: RoomId, child: RoomId, SpaceChildPatch)
    /// The `m.space.parent` event of `parent` in `child` (`m.space.parent.yaml`: the state key is the parent's ID).
    case spaceParent(child: RoomId, parent: RoomId, SpaceParentPatch)
    /// `m.room.topic` of a room.
    case topic(RoomId, TopicPatch)
    /// One push rule.
    case pushRule(PushRuleTarget, PushRulePatch)
    /// A room's tags.
    case roomTags(RoomId, TagPatch)
    /// `m.identity_server`.
    case identityServer(IdentityServerPatch)
    /// `m.accepted_terms`.
    case acceptedTerms(AcceptedTermsPatch)
    /// The account's global `app.fabric.activity_lines`: Settings' choice for one kind of activity line.
    case activityLines(GlobalActivityLinesPatch)
    /// One room's `app.fabric.activity_lines`: the conversation's overrides.
    case roomActivityLines(RoomId, RoomActivityLinesPatch)

    /// The lowest payload version of the edit command and of its intent that expresses this edit, which the new build
    /// writes it at (backbone 4.2): every edit version 1 knew is still written at 1, so an older build keeps running
    /// it; version 2 added the activity-line edits (DESIGN 3.8.8.6) and version 3 an image's description
    /// (`ImagePackPatch.describeImage`). An older build holds a row of a version it does not read as foreign: it is
    /// neither run nor lost, and only that document's lane waits behind it.
    package var minimumPayloadVersion: Int64 {
        switch self {
        case .imagePack(_, _, .describeImage): 3
        case .activityLines, .roomActivityLines: 2
        case .direct, .ignoredUsers, .recentEmoji, .invitePermission, .imagePackRooms, .keyBackup, .secretStorageKey, .secret, .defaultKey,
            .rollbackMarker, .retiredRollbackMarker, .powerLevels, .pinnedEvents, .imagePack, .serverACL, .canonicalAlias, .spaceChild, .spaceParent,
            .topic, .pushRule, .roomTags, .identityServer, .acceptedTerms:
            1
        }
    }

    /// The document's key; an event type that does not validate (never the case for the types Fabric
    /// names, all non-empty constants or a validated ID appended to one), or a room tag longer than 255 bytes, throws.
    package func documentKey() throws(IdentifierError) -> SharedDocumentKey {
        switch self {
        case .direct: .globalAccountData(try EventType("m.direct"))
        case .ignoredUsers: .globalAccountData(try EventType("m.ignored_user_list"))
        case .recentEmoji: .globalAccountData(try EventType("m.recent_emoji"))
        case .invitePermission: .globalAccountData(try EventType("m.invite_permission_config"))
        case .imagePackRooms: .globalAccountData(try EventType("m.image_pack.rooms"))
        case .keyBackup: .globalAccountData(try EventType("m.key_backup"))
        case .secretStorageKey(let id, _): .globalAccountData(try EventType("m.secret_storage.key.\(id.rawValue)"))
        case .secret(let name, _): .globalAccountData(try EventType(name.wireValue))
        case .defaultKey: .globalAccountData(try EventType("m.secret_storage.default_key"))
        case .rollbackMarker: .globalAccountData(try EventType(RollbackMarkerDocument.type))
        case .retiredRollbackMarker(let device): .globalAccountData(try EventType(RollbackMarkerDocument.legacyTypePrefix + device.rawValue))
        case .powerLevels(let room, _, _): .state(room, try EventType(StateTypes.powerLevels), StateKey(""))
        case .pinnedEvents(let room, _): .state(room, try EventType("m.room.pinned_events"), StateKey(""))
        case .imagePack(let room, let key, _): .state(room, try EventType("m.room.image_pack"), key)
        case .serverACL(let room, _, _): .state(room, try EventType("m.room.server_acl"), StateKey(""))
        case .canonicalAlias(let room, _): .state(room, try EventType("m.room.canonical_alias"), StateKey(""))
        case .spaceChild(let space, let child, _): .state(space, try EventType("m.space.child"), StateKey(child.rawValue))
        case .spaceParent(let child, let parent, _): .state(child, try EventType("m.space.parent"), StateKey(parent.rawValue))
        case .topic(let room, _): .state(room, try EventType("m.room.topic"), StateKey(""))
        case .pushRule(let target, _): .pushRule(target.kind, target.rule)
        case .roomTags(let room, let patch): .roomTags(try Self.withinTagLimit(room, patch))
        case .identityServer: .globalAccountData(try EventType("m.identity_server"))
        case .acceptedTerms: .globalAccountData(try EventType("m.accepted_terms"))
        case .activityLines: .globalAccountData(try EventType(ActivityLinesDocument.type))
        case .roomActivityLines(let room, _): .roomAccountData(room, try EventType(ActivityLinesDocument.type))
        }
    }

    /// `room`, once `patch` names a tag within the spec's 255 bytes (`tags.md`): a longer name is refused before any
    /// command carries it, so nothing the spec forbids reaches the server.
    private static func withinTagLimit(_ room: RoomId, _ patch: TagPatch) throws(IdentifierError) -> RoomId {
        let name: TagName =
            switch patch {
            case .add(let tag, _), .remove(let tag): tag
            }
        let bytes = name.wireValue.utf8.count
        guard bytes <= TagName.maximumBytes else {
            throw .tooLong(bytes: bytes, limit: TagName.maximumBytes)
        }
        return room
    }

    /// Decodes `[document, parts..., patch]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "edit")
        let parts = tagged.parts
        switch (tagged.tag, parts.count) {
        case ("direct", 1): self = .direct(try DirectPatch(json: parts[0]))
        case ("ignoredUsers", 1): self = .ignoredUsers(try IgnorePatch(json: parts[0]))
        case ("recentEmoji", 1): self = .recentEmoji(try RecentEmojiPatch(json: parts[0]))
        case ("invitePermission", 1): self = .invitePermission(try InvitePermissionPatch(json: parts[0]))
        case ("imagePackRooms", 1): self = .imagePackRooms(try ImagePackRoomsPatch(json: parts[0]))
        case ("keyBackup", 1): self = .keyBackup(try KeyBackupPatch(json: parts[0]))
        case ("secretStorageKey", 2):
            self = .secretStorageKey(try SecretStorageKeyID(json: parts[0]), try SecretStorageKeyPatch(json: parts[1]))
        case ("secret", 2): self = .secret(try SecretName(json: parts[0]), try SecretPatch(json: parts[1]))
        case ("defaultKey", 1): self = .defaultKey(try DefaultKeyPatch(json: parts[0]))
        case ("rollbackMarker", 2): self = .rollbackMarker(try DeviceId(json: parts[0]), try RollbackMarkerPatch(json: parts[1]))
        case ("retiredRollbackMarker", 1): self = .retiredRollbackMarker(try DeviceId(json: parts[0]))
        case ("powerLevels", 3):
            self = .powerLevels(try RoomId(json: parts[0]), try PowerLevelPatch(json: parts[1]), try ElevatedCreators(json: parts[2]))
        case ("pinnedEvents", 2): self = .pinnedEvents(try RoomId(json: parts[0]), try PinnedPatch(json: parts[1]))
        case ("imagePack", 3): self = .imagePack(try RoomId(json: parts[0]), try StateKey(json: parts[1]), try ImagePackPatch(json: parts[2]))
        case ("serverACL", 3):
            self = .serverACL(try RoomId(json: parts[0]), try ServerACLPatch(json: parts[1]), ServerACLGuard(keeping: try ServerName(json: parts[2])))
        case ("canonicalAlias", 2): self = .canonicalAlias(try RoomId(json: parts[0]), try CanonicalAliasPatch(json: parts[1]))
        case ("spaceChild", 3):
            self = .spaceChild(space: try RoomId(json: parts[0]), child: try RoomId(json: parts[1]), try SpaceChildPatch(json: parts[2]))
        case ("spaceParent", 3):
            self = .spaceParent(child: try RoomId(json: parts[0]), parent: try RoomId(json: parts[1]), try SpaceParentPatch(json: parts[2]))
        case ("topic", 2): self = .topic(try RoomId(json: parts[0]), try TopicPatch(json: parts[1]))
        case ("pushRule", 2): self = .pushRule(try PushRuleTarget(json: parts[0]), try PushRulePatch(json: parts[1]))
        case ("roomTags", 2): self = .roomTags(try RoomId(json: parts[0]), try TagPatch(json: parts[1]))
        case ("identityServer", 1): self = .identityServer(try IdentityServerPatch(json: parts[0]))
        case ("acceptedTerms", 1): self = .acceptedTerms(try AcceptedTermsPatch(json: parts[0]))
        case ("activityLines", 1): self = .activityLines(try GlobalActivityLinesPatch(json: parts[0]))
        case ("roomActivityLines", 2): self = .roomActivityLines(try RoomId(json: parts[0]), try RoomActivityLinesPatch(json: parts[1]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `[document, parts..., patch]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .direct(let patch): ["direct", patch.jsonValue()]
        case .ignoredUsers(let patch): ["ignoredUsers", patch.jsonValue()]
        case .recentEmoji(let patch): ["recentEmoji", patch.jsonValue()]
        case .invitePermission(let patch): ["invitePermission", patch.jsonValue()]
        case .imagePackRooms(let patch): ["imagePackRooms", patch.jsonValue()]
        case .keyBackup(let patch): ["keyBackup", patch.jsonValue()]
        case .secretStorageKey(let id, let patch): ["secretStorageKey", id.jsonValue(), patch.jsonValue()]
        case .secret(let name, let patch): ["secret", name.jsonValue(), patch.jsonValue()]
        case .defaultKey(let patch): ["defaultKey", patch.jsonValue()]
        case .rollbackMarker(let device, let patch): ["rollbackMarker", device.jsonValue(), patch.jsonValue()]
        case .retiredRollbackMarker(let device): ["retiredRollbackMarker", device.jsonValue()]
        case .powerLevels(let room, let patch, let creators): ["powerLevels", room.jsonValue(), patch.jsonValue(), creators.jsonValue()]
        case .pinnedEvents(let room, let patch): ["pinnedEvents", room.jsonValue(), patch.jsonValue()]
        case .imagePack(let room, let key, let patch): ["imagePack", room.jsonValue(), key.jsonValue(), patch.jsonValue()]
        case .serverACL(let room, let patch, let guarding): ["serverACL", room.jsonValue(), patch.jsonValue(), guarding.server.jsonValue()]
        case .canonicalAlias(let room, let patch): ["canonicalAlias", room.jsonValue(), patch.jsonValue()]
        case .spaceChild(let space, let child, let patch): ["spaceChild", space.jsonValue(), child.jsonValue(), patch.jsonValue()]
        case .spaceParent(let child, let parent, let patch): ["spaceParent", child.jsonValue(), parent.jsonValue(), patch.jsonValue()]
        case .topic(let room, let patch): ["topic", room.jsonValue(), patch.jsonValue()]
        case .pushRule(let target, let patch): ["pushRule", target.jsonValue(), patch.jsonValue()]
        case .roomTags(let room, let patch): ["roomTags", room.jsonValue(), patch.jsonValue()]
        case .identityServer(let patch): ["identityServer", patch.jsonValue()]
        case .acceptedTerms(let patch): ["acceptedTerms", patch.jsonValue()]
        case .activityLines(let patch): ["activityLines", patch.jsonValue()]
        case .roomActivityLines(let room, let patch): ["roomActivityLines", room.jsonValue(), patch.jsonValue()]
        }
    }
}

/// The creators of a room whose power stands above every integer (room version 12, DC 9.7): DC 13.3 never
/// writes them into `users`, so a `setUser` naming one fails the precondition. Empty for earlier versions,
/// where a creator is an ordinary user, and when the store does not know the room's create event (the
/// server then refuses such a write itself).
package struct ElevatedCreators: Sendable, Hashable, JSONCodable {
    /// No elevated creators.
    package static let none = ElevatedCreators(users: [])

    /// The users, in the create event's order.
    package let users: [UserId]

    /// Creators from their IDs.
    package init(users: [UserId]) {
        self.users = users
    }

    /// The elevated creators of `creators`: all of them when their version puts them above every integer.
    package init(_ creators: RoomCreators) {
        switch creators.privilege {
        case .aboveEveryInteger: users = creators.users
        case .powerLevelsOnly: users = []
        }
    }

    /// Decodes an array of user IDs.
    package init(json: JSONView) throws(JSONDecodingError) {
        users = try [UserId](json: json)
    }

    /// Encodes an array of user IDs.
    package func jsonValue() -> JSONValue {
        .array(users.map { $0.jsonValue() })
    }

    /// Whether `user` is one of them.
    func contains(_ user: UserId) -> Bool {
        users.contains(user)
    }
}

/// An edit with its document key, validated together, which is what every step, lane and pending row uses
/// (the key cannot disagree with the patch).
package struct KeyedDocumentEdit: Sendable, Hashable, JSONCodable {
    /// The document.
    package let key: SharedDocumentKey
    /// The edit.
    package let edit: SharedDocumentEdit

    /// The edit with its key.
    package init(_ edit: SharedDocumentEdit) throws(IdentifierError) {
        key = try edit.documentKey()
        self.edit = edit
    }

    /// Decodes the edit and derives its key again.
    package init(json: JSONView) throws(JSONDecodingError) {
        let edit = try SharedDocumentEdit(json: json)
        do {
            try self.init(edit)
        } catch {
            throw TaggedJSON.violation("editKey")
        }
    }

    /// Encodes the edit; the key is derived on decoding.
    package func jsonValue() -> JSONValue {
        edit.jsonValue()
    }

    /// The edit's serial lane (`LaneKey.sharedDocument`, backbone 4.3).
    package var lane: Lane {
        .serial(.sharedDocument(key))
    }

    /// The lowest payload version that expresses the edit (`SharedDocumentEdit.minimumPayloadVersion`).
    package var minimumPayloadVersion: Int64 {
        edit.minimumPayloadVersion
    }
}
