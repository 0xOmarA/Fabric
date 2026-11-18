package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// Names one image pack: the room that holds it and the state key of its `m.room.image_pack` event. An empty state
/// key has no special meaning; it is one more identifier (`image_packs.md`).
package struct ImagePackID: Sendable, Hashable {
    /// The room that defines the pack.
    package let room: RoomId
    /// The state key of the pack's event.
    package let stateKey: String

    /// An identifier from its parts.
    package init(room: RoomId, stateKey: String) {
        self.room = room
        self.stateKey = stateKey
    }
}

/// Why a pack is offered in a room, which is also the order packs are presented in (`image_packs.md`, source
/// priority).
package enum ImagePackSource: Sendable, Hashable {
    /// The user enabled it for every room in `m.image_pack.rooms`.
    case enabledGlobally
    /// The room the user is interacting in defines it.
    case thisRoom
    /// A space the room belongs to defines it.
    case space(RoomId)
}

/// What an image pack is called (`m.room.image_pack.yaml`: "If absent, clients SHOULD use the room's name and avatar as
/// the pack's display name and avatar").
package enum ImagePackName: Sendable, Equatable {
    /// The pack's own `display_name`.
    case declared(UserText)
    /// The defining room's display name, before localisation: its `m.room.name`, otherwise the name DC computes for it
    /// (DC 10.2), or its ID when the store knows nothing else.
    case room(RoomDisplayName)
}

/// One image pack as the composer's emote picker and the sticker picker use it.
package struct ImagePack: Sendable, Equatable {
    /// Which pack.
    package let id: ImagePackID
    /// Why it is offered.
    package let source: ImagePackSource
    /// The pack's display name, or the defining room's when the pack states none.
    package let name: ImagePackName
    /// Who the images are credited to, when the pack says.
    package let attribution: UserText?
    /// The pack's avatar, or the defining room's when the pack states none; absent when neither has one.
    package let avatar: MxcUri?
    /// What the pack's images are for; absent or empty means both emoticons and stickers (`offers(_:)`).
    package let usage: [ImagePackUsage]?
    /// The pack's images, including ones with malformed shortcodes, which a client renders so people can correct
    /// them.
    package let images: [ImagePackImage]
    /// The defining room's display name, which the pickers' pack header names the pack's source by (DESIGN.md C57).
    package let roomName: RoomDisplayName

    /// A pack from its parts; its room is named by its ID unless `roomName` says otherwise.
    package init(
        id: ImagePackID, source: ImagePackSource, name: ImagePackName, attribution: UserText?, avatar: MxcUri?, usage: [ImagePackUsage]?,
        images: [ImagePackImage], roomName: RoomDisplayName? = nil
    ) {
        self.roomName = roomName ?? .roomId(id.room)
        self.id = id
        self.source = source
        self.name = name
        self.attribution = attribution
        self.avatar = avatar
        self.usage = usage
        self.images = images
    }

    /// The pack an event's content describes, its missing name and avatar taken from the defining room.
    init(id: ImagePackID, source: ImagePackSource, content: ImagePackContent, room: PackRoomFallback) {
        self.init(
            id: id, source: source, name: content.pack?.displayName.map { .declared(UserText($0)) } ?? .room(room.name),
            attribution: content.pack?.attribution.map(UserText.init), avatar: content.pack?.avatarUrl ?? room.avatar, usage: content.pack?.usage,
            images: content.images, roomName: room.name)
    }

    /// Whether the pack offers its images as `usage`. The schema's `usage` reads "If absent or empty, all usage types are
    /// assumed", so a pack without it and a pack with an empty array both offer every usage; the decoder keeps the array
    /// as sent, and this is the one place that reads it.
    package func offers(_ usage: ImagePackUsage) -> Bool {
        guard let declared = self.usage, !declared.isEmpty else {
            return true
        }
        return declared.contains(usage)
    }
}

/// The image packs a room offers its user and the rooms whose packs the store may not hold completely.
///
/// A room loaded with only the skeleton's state types has no `m.room.image_pack` events in the store whether or not it
/// defines packs, so the form that lists packs asks for the full state of every room named in `incompleteRooms`
/// (`RefreshRoomStateKind`) and reads again.
package struct ImagePackSet: Sendable, Equatable {
    /// The packs to offer, in priority order.
    package let packs: [ImagePack]
    /// The rooms whose state coverage is not full, so packs may be missing from `packs`.
    package let incompleteRooms: [RoomId]

    /// A set from its parts.
    package init(packs: [ImagePack], incompleteRooms: [RoomId]) {
        self.packs = packs
        self.incompleteRooms = incompleteRooms
    }
}

/// The image packs a room offers its user, from the account store (`image_packs.md`).
///
/// ```swift
/// let set = try ImagePacks.available(in: room, in: snapshot)
/// ```
package enum ImagePacks {
    /// How many canonical spaces above a room are searched for packs (`image_packs.md`: "implementations SHOULD impose a
    /// reasonable limit on the traversal depth"): the room's canonical space is the first.
    package static let spaceDepthLimit = 5

    /// The packs to offer in `room`, in the specified priority: first the packs the user enabled for every room (in the
    /// document's order), then the packs the room defines, then the packs of the room's canonical spaces, nearest first
    /// (`canonicalSpaces(of:in:)`). A pack reachable by several routes appears once, under the first; a globally enabled
    /// pack whose reference cannot be resolved (`ImagePackReferences`) is not offered.
    package static func available<Store: RoomStateQuerying & ~Copyable>(in room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> ImagePackSet
    {
        var packs: [ImagePack] = []
        var seen: Set<ImagePackID> = []
        var incomplete: [RoomId] = []
        for id in try enabled(in: store) {
            try append(id, as: .enabledGlobally, into: &packs, seen: &seen, incomplete: &incomplete, in: store)
        }
        let routes = [PackRoute(room: room, source: .thisRoom)] + (try canonicalSpaces(of: room, in: store)).map { PackRoute(room: $0, source: .space($0)) }
        for route in routes {
            if try !hasFullState(route.room, in: store), !incomplete.contains(route.room) {
                incomplete.append(route.room)
            }
            for id in try defined(by: route.room, in: store) {
                try append(id, as: route.source, into: &packs, seen: &seen, incomplete: &incomplete, in: store)
            }
        }
        return ImagePackSet(packs: packs, incompleteRooms: incomplete)
    }

    /// The canonical spaces whose packs `room` surfaces, nearest first (`image_packs.md`, space image packs): the room's
    /// canonical parent, then that space's canonical parent, and so on, while the user is joined to the space, never
    /// visiting a room twice (a cycle ends the walk) and at most `spaceDepthLimit` of them. A room's canonical parent is
    /// its `m.space.parent` with `canonical: true` and a non-empty `via` (without one the room is not part of the space,
    /// `m.space.parent.yaml`), the lowest room ID by code points when several are canonical. A space the user has not
    /// joined contributes nothing and ends the walk, since the store does not follow its state.
    package static func canonicalSpaces<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> [RoomId]
    {
        var chain: [RoomId] = []
        var visited: Set<RoomId> = [room]
        var current = room
        while chain.count < spaceDepthLimit, let parent = try canonicalParent(of: current, in: store), visited.insert(parent).inserted {
            guard try isJoined(parent, in: store) else {
                break
            }
            chain.append(parent)
            current = parent
        }
        return chain
    }

    /// The canonical parent of `room`, when it states one.
    private static func canonicalParent<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure) -> RoomId? {
        guard case .interned(let nid) = try store.lookup(room) else {
            return nil
        }
        var parents: [RoomId] = []
        for key in try RoomSettingsReading.stateKeys(room: nid, type: "m.space.parent", in: store) {
            guard let parent = try? RoomId(key), let view = try RoomSettingsReading.stateContent(room: nid, type: "m.space.parent", stateKey: key, in: store),
                let content = try? SpaceParentContent(json: view), content.canonical == true, let via = content.via, !via.isEmpty
            else {
                continue
            }
            parents.append(parent)
        }
        return parents.min { $0.rawValue.utf8.lexicographicallyPrecedes($1.rawValue.utf8) }
    }

    /// Whether the account's own membership in `room` is `join`.
    static func isJoined<Store: RoomStateQuerying & ~Copyable>(_ room: RoomId, in store: borrowing Store) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try store.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store) else {
            return false
        }
        return meta.ownMembership == .joined
    }

    /// Whether the store holds the whole current state of `room`.
    private static func hasFullState<Store: RoomStateQuerying & ~Copyable>(_ room: RoomId, in store: borrowing Store) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try store.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store),
            case .full = meta.stateCoverage
        else {
            return false
        }
        return true
    }

    /// The packs the account enabled globally, in the document's order.
    static func enabled<Store: RoomStateQuerying & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [ImagePackID] {
        guard let document = try RoomSettingsReading.globalContent("m.image_pack.rooms", in: store),
            let content = try? ImagePackRoomsContent(json: document.root)
        else {
            return []
        }
        var ids: [ImagePackID] = []
        for member in content.rooms.members {
            guard let room = try? RoomId(member.key.rawValue), case .object(let packs) = member.value else {
                continue
            }
            ids += packs.members.map { ImagePackID(room: room, stateKey: $0.key.rawValue) }
        }
        return ids
    }

    /// The packs `room` defines, by state key.
    private static func defined<Store: RoomStateQuerying & ~Copyable>(by room: RoomId, in store: borrowing Store) throws(StoreFailure) -> [ImagePackID] {
        guard case .interned(let nid) = try store.lookup(room) else {
            return []
        }
        return try RoomSettingsReading.stateKeys(room: nid, type: "m.room.image_pack", in: store).map { ImagePackID(room: room, stateKey: $0) }
    }

    /// Adds the pack `id` names unless it was added. A pack that does not resolve is skipped, and its room is noted as
    /// incomplete when the store cannot confirm the pack's absence (the room is not in the store, or its coverage does
    /// not reach image packs).
    private static func append<Store: RoomStateQuerying & ~Copyable>(
        _ id: ImagePackID, as source: ImagePackSource, into packs: inout [ImagePack], seen: inout Set<ImagePackID>, incomplete: inout [RoomId],
        in store: borrowing Store
    ) throws(StoreFailure) {
        guard !seen.contains(id) else {
            return
        }
        switch try resolve(id, as: source, in: store) {
        case .resolved(let pack):
            seen.insert(id)
            packs.append(pack)
        case .unresolved(.roomNotInStore), .unresolved(.packNotLoaded):
            if !incomplete.contains(id.room) {
                incomplete.append(id.room)
            }
        case .unresolved(.roomNotJoined), .unresolved(.packAbsent), .unresolved(.packInvalid):
            break
        }
    }

    /// The pack `id` names as the store holds it: resolved only in a room the user is joined to whose current state
    /// holds a pack event that decodes, with the room's name and avatar where the pack states none.
    static func resolve<Store: RoomStateQuerying & ~Copyable>(_ id: ImagePackID, as source: ImagePackSource, in store: borrowing Store)
        throws(StoreFailure) -> ImagePackResolution
    {
        guard case .interned(let nid) = try store.lookup(id.room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store) else {
            return .unresolved(.roomNotInStore)
        }
        guard meta.ownMembership == .joined else {
            return .unresolved(.roomNotJoined)
        }
        guard let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.image_pack", stateKey: id.stateKey, in: store) else {
            switch try RoomSettingsReading.absence(of: "m.room.image_pack", in: nid, in: store) {
            case .confirmed: return .unresolved(.packAbsent)
            case .unknown: return .unresolved(.packNotLoaded)
            }
        }
        guard let content = try? ImagePackContent(json: view) else {
            return .unresolved(.packInvalid)
        }
        return .resolved(ImagePack(id: id, source: source, content: content, room: try PackRoomFallback.read(id.room, nid, in: store)))
    }
}

/// How a reference to an image pack resolves against the store (`ImagePackReferences`, `ImagePacks.available`).
package enum ImagePackResolution: Sendable, Equatable {
    /// The pack, as the store holds it.
    case resolved(ImagePack)
    /// The store does not show the pack, for this reason.
    case unresolved(UnresolvedImagePack)
}

/// Why a referenced image pack is not shown.
package enum UnresolvedImagePack: Sendable, Equatable {
    /// The store has never held the room: it was never joined here, or was forgotten.
    case roomNotInStore
    /// The user is not joined to the room (left, kicked, banned, invited), so its state is not followed.
    case roomNotJoined
    /// The room's state holds no pack under that state key: it was deleted, or never existed.
    case packAbsent
    /// The store holds only part of the room's state, so the pack may exist but is not loaded.
    case packNotLoaded
    /// The pack's event does not decode as an image pack.
    case packInvalid
}

/// The defining room's name and avatar, which a pack without its own uses (`m.room.image_pack.yaml`).
struct PackRoomFallback: Sendable {
    /// The room's display name: `m.room.name`, else the summary's computed name, else the room ID.
    let name: RoomDisplayName
    /// The room's `m.room.avatar` URL, when it has one.
    let avatar: MxcUri?

    /// The fallback of `room` (interned as `nid`) from the store.
    static func read<Store: RoomStateQuerying & ~Copyable>(_ room: RoomId, _ nid: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> PackRoomFallback
    {
        let avatar = try RoomSettingsReading.stateContent(room: nid, type: "m.room.avatar", stateKey: "", in: store)
            .flatMap { try? RoomAvatarContent(json: $0) }?.url
        if let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.name", stateKey: "", in: store),
            let content = try? RoomNameContent(json: view), !content.name.isEmpty
        {
            return PackRoomFallback(name: .named(UserText(content.name)), avatar: avatar)
        }
        guard let bytes = try store.query(PackRoomNameQuery.ofRoom, nid).first else {
            return PackRoomFallback(name: .roomId(room), avatar: avatar)
        }
        return PackRoomFallback(name: try EncodedRoomDisplayName(bytes: bytes).decoded(), avatar: avatar)
    }
}

/// A room's computed display name, as the summary projection stored it.
enum PackRoomNameQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The encoded display name.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT display_name FROM room_summary WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room whose own packs are offered, and why.
private struct PackRoute {
    /// The room that defines the packs.
    let room: RoomId
    /// Why its packs are offered.
    let source: ImagePackSource
}
