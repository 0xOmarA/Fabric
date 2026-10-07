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

/// One image pack as the composer's emote picker and the sticker picker use it.
package struct ImagePack: Sendable, Equatable {
    /// Which pack.
    package let id: ImagePackID
    /// Why it is offered.
    package let source: ImagePackSource
    /// The pack's display name, when it has one.
    package let name: UserText?
    /// Who the images are credited to, when the pack says.
    package let attribution: UserText?
    /// The pack's avatar, when it has one.
    package let avatar: MxcUri?
    /// What the pack's images are for; absent means both emoticons and stickers.
    package let usage: [ImagePackUsage]?
    /// The pack's images, including ones with malformed shortcodes, which a client renders so people can correct
    /// them.
    package let images: [ImagePackImage]

    /// A pack from its parts.
    package init(
        id: ImagePackID, source: ImagePackSource, name: UserText?, attribution: UserText?, avatar: MxcUri?, usage: [ImagePackUsage]?, images: [ImagePackImage]
    ) {
        self.id = id
        self.source = source
        self.name = name
        self.attribution = attribution
        self.avatar = avatar
        self.usage = usage
        self.images = images
    }

    /// The pack an event's content describes.
    init(id: ImagePackID, source: ImagePackSource, content: ImagePackContent) {
        self.init(
            id: id, source: source, name: content.pack?.displayName.map(UserText.init), attribution: content.pack?.attribution.map(UserText.init),
            avatar: content.pack?.avatarUrl, usage: content.pack?.usage, images: content.images)
    }

    /// Whether the pack offers its images as `usage`.
    package func offers(_ usage: ImagePackUsage) -> Bool {
        guard let declared = self.usage else {
            return true
        }
        return declared.contains(usage)
    }
}

/// The image packs a room offers its user, from the account store (`image_packs.md`).
///
/// ```swift
/// let packs = try ImagePacks.available(in: room, spaces: [space], in: snapshot)
/// ```
package enum ImagePacks {
    /// The packs to offer in `room`, in the specified priority: first the packs the user enabled for every room,
    /// then the packs the room defines, then the packs of `spaces` (the room's canonical spaces, nearest first,
    /// which the caller takes from the space graph with its own depth limit). A pack reachable by several routes
    /// appears once, under the first.
    package static func available<Store: RoomStateQuerying & ~Copyable>(in room: RoomId, spaces: [RoomId], in store: borrowing Store)
        throws(StoreFailure) -> [ImagePack]
    {
        var packs: [ImagePack] = []
        var seen: Set<ImagePackID> = []
        for id in try enabled(in: store) {
            try append(id, as: .enabledGlobally, into: &packs, seen: &seen, in: store)
        }
        for id in try defined(by: room, in: store) {
            try append(id, as: .thisRoom, into: &packs, seen: &seen, in: store)
        }
        for space in spaces {
            for id in try defined(by: space, in: store) {
                try append(id, as: .space(space), into: &packs, seen: &seen, in: store)
            }
        }
        return packs
    }

    /// The packs the account enabled globally, in the document's order.
    private static func enabled<Store: RoomStateQuerying & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [ImagePackID] {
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

    /// Adds the pack `id` names unless it was added, or its event is absent or invalid.
    private static func append<Store: RoomStateQuerying & ~Copyable>(
        _ id: ImagePackID, as source: ImagePackSource, into packs: inout [ImagePack], seen: inout Set<ImagePackID>, in store: borrowing Store
    ) throws(StoreFailure) {
        guard !seen.contains(id), case .interned(let nid) = try store.lookup(id.room),
            let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.image_pack", stateKey: id.stateKey, in: store),
            let content = try? ImagePackContent(json: view)
        else {
            return
        }
        seen.insert(id)
        packs.append(ImagePack(id: id, source: source, content: content))
    }
}
