internal import FabricCore
package import FabricProtocol
package import FabricSync

/// One sticker the picker offers: an image of a pack that offers stickers (`image_packs.md`, "usage").
nonisolated package struct StickerChoice: Sendable, Equatable {
    /// The pack the image is in.
    package let pack: ImagePackID
    /// The image, sent as it is (`StickerContent(packImage:)`).
    package let image: ImagePackImage

    /// A choice of `image` in `pack`.
    package init(pack: ImagePackID, image: ImagePackImage) {
        self.pack = pack
        self.image = image
    }

    /// What the sticker is called: its body, else its shortcode (DESIGN.md C57: each sticker is a button labelled with
    /// its body, else its shortcode; the body sent follows the same rule, `image_packs.md` "Sending stickers").
    package var label: String {
        image.body.flatMap { $0.isEmpty ? nil : $0 } ?? image.shortcode
    }

    /// The key Recents remembers it by.
    package var key: StickerKey {
        StickerKey(pack: pack, shortcode: image.shortcode)
    }
}

/// Names one sticker across launches: its pack and its shortcode, never its image, so a sticker whose pack changed is
/// shown as the pack now holds it, and one whose pack or image went is not shown.
nonisolated package struct StickerKey: Sendable, Hashable {
    /// The pack.
    package let pack: ImagePackID
    /// The image's shortcode in the pack.
    package let shortcode: String

    /// A key from its parts.
    package init(pack: ImagePackID, shortcode: String) {
        self.pack = pack
        self.shortcode = shortcode
    }

    /// The key as stored: the pack's room, its state key and the shortcode.
    package var stored: [String] {
        [pack.room.rawValue, pack.stateKey, shortcode]
    }

    /// The key a stored entry names; nil for an entry that is not one.
    package init?(stored: [String]) {
        guard stored.count == 3, let room = try? RoomId(stored[0]) else {
            return nil
        }
        self.init(pack: ImagePackID(room: room, stateKey: stored[1]), shortcode: stored[2])
    }
}

/// The packs the sticker picker shows in one conversation (DESIGN.md C57): those the conversation offers
/// (`ImagePacks.available`, in its priority order) that offer stickers and hold an image, each with its images in the
/// pack's order.
nonisolated package struct StickerShelf: Sendable, Equatable {
    /// The packs, in priority order.
    package let packs: [ImagePack]

    /// The shelf of the packs `available` offers.
    package init(available: [ImagePack]) {
        packs = available.filter { $0.offers(.sticker) && !$0.images.isEmpty }
    }

    /// The stickers of `pack`.
    package func stickers(of pack: ImagePack) -> [StickerChoice] {
        pack.images.map { StickerChoice(pack: pack.id, image: $0) }
    }

    /// The sticker `key` names, when one of the shelf's packs holds it.
    package func sticker(_ key: StickerKey) -> StickerChoice? {
        guard let pack = packs.first(where: { $0.id == key.pack }), let image = pack.images.first(where: { $0.shortcode == key.shortcode }) else {
            return nil
        }
        return StickerChoice(pack: pack.id, image: image)
    }

    /// The images of `pack` counted by usage: stickers and emoji, an image of a pack that names no usage counting in both
    /// (DESIGN.md C57's pack header).
    package static func counts(of pack: ImagePack) -> (stickers: Int, emoji: Int) {
        (pack.offers(.sticker) ? pack.images.count : 0, pack.offers(.emoticon) ? pack.images.count : 0)
    }
}

/// The last stickers sent from this Mac, newest first, at most `limit` (DESIGN.md C57's Recents), kept by key through
/// `keep` so they come back after a relaunch. Recents shows only those a conversation's shelf holds
/// (`shown(on:)`): a room's pack is offered only in that room unless it is used in all conversations.
///
/// ```swift
/// let recents = StickerRecents(stored: preferences.recentStickers) { preferences.recentStickers = $0 }
/// recents.record(choice.key)
/// let row = recents.shown(on: shelf)
/// ```
@MainActor
package final class StickerRecents {
    /// The most stickers kept.
    package static let limit = 16

    /// The keys, newest first.
    package private(set) var keys: [StickerKey]
    /// Stores each change.
    private let keep: @MainActor ([[String]]) -> Void

    /// Recents read from `stored`, oldest entries past the limit and entries that are not keys left out, each change
    /// handed to `keep`.
    package init(stored: [[String]] = [], keep: @escaping @MainActor ([[String]]) -> Void = { _ in }) {
        var keys: [StickerKey] = []
        for entry in stored {
            if let key = StickerKey(stored: entry), !keys.contains(key) {
                keys.append(key)
            }
        }
        self.keys = Array(keys.prefix(Self.limit))
        self.keep = keep
    }

    /// Puts `key` first, once, and drops what falls past the limit.
    package func record(_ key: StickerKey) {
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        keys = Array(keys.prefix(Self.limit))
        keep(keys.map(\.stored))
    }

    /// The recent stickers `shelf` holds, newest first.
    package func shown(on shelf: StickerShelf) -> [StickerChoice] {
        keys.compactMap { shelf.sticker($0) }
    }
}
