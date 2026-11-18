import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import Testing

/// The sticker picker's packs and Recents (DESIGN.md C57): only packs that offer stickers and hold an image are shown, in
/// the order the conversation offers them; Recents keeps the last sixteen stickers sent, newest first and once each,
/// survives a relaunch through what it stores, and shows only stickers whose pack the conversation offers.
@MainActor
struct StickerShelfTests {
    /// The design room.
    nonisolated static let design = try! RoomId("!design:fabric.test")
    /// Another room.
    nonisolated static let other = try! RoomId("!other:fabric.test")

    /// A pack of `room` under `key` with `shortcodes`, used as `usage`.
    static func pack(_ room: RoomId, _ key: String, usage: [ImagePackUsage]?, _ shortcodes: [String]) -> ImagePack {
        ImagePack(
            id: ImagePackID(room: room, stateKey: key), source: .thisRoom, name: .declared(UserText(key)), attribution: nil, avatar: nil,
            usage: usage, images: shortcodes.map { ImagePackImage(shortcode: $0, url: try! MxcUri("mxc://fabric.test/\($0)"), body: "The \($0)") })
    }

    /// A pack for emoji alone, and an empty pack, are left out; a pack naming no usage, or both, is kept, in order.
    @Test func shelfKeepsOnlyPacksOfferingStickersWithImages() {
        // Arrange
        let emojiOnly = Self.pack(Self.design, "emoji", usage: [.emoticon], ["smile"])
        let empty = Self.pack(Self.design, "empty", usage: [.sticker], [])
        let both = Self.pack(Self.design, "both", usage: [.sticker, .emoticon], ["wave"])
        let unstated = Self.pack(Self.other, "unstated", usage: nil, ["cat"])
        let stickers = Self.pack(Self.design, "stickers", usage: [.sticker], ["dog"])

        // Act
        let shelf = StickerShelf(available: [emojiOnly, empty, both, unstated, stickers])

        // Assert
        #expect(shelf.packs.map(\.id.stateKey) == ["both", "unstated", "stickers"])
        #expect(shelf.stickers(of: both).map(\.label) == ["The wave"])
    }

    /// A sticker is named by its body, else its shortcode.
    @Test func stickerIsNamedByItsBodyElseItsShortcode() {
        // Arrange
        let id = ImagePackID(room: Self.design, stateKey: "p")
        let bodied = StickerChoice(pack: id, image: ImagePackImage(shortcode: "wave", url: try! MxcUri("mxc://fabric.test/w"), body: "Waving hand"))
        let empty = StickerChoice(pack: id, image: ImagePackImage(shortcode: "cat", url: try! MxcUri("mxc://fabric.test/c"), body: ""))
        let none = StickerChoice(pack: id, image: ImagePackImage(shortcode: "dog", url: try! MxcUri("mxc://fabric.test/d")))

        // Act
        let labels = [bodied, empty, none].map(\.label)

        // Assert
        #expect(labels == ["Waving hand", "cat", "dog"])
    }

    /// Recents puts the newest first, keeps each sticker once, holds sixteen, and stores each change.
    @Test func recentsKeepsTheLastSixteenNewestFirstOnceEach() {
        // Arrange
        var stored: [[String]] = []
        let recents = StickerRecents { stored = $0 }
        let id = ImagePackID(room: Self.design, stateKey: "p")

        // Act
        for index in 0..<20 {
            recents.record(StickerKey(pack: id, shortcode: "s\(index)"))
        }
        recents.record(StickerKey(pack: id, shortcode: "s10"))

        // Assert
        #expect(recents.keys.count == StickerRecents.limit)
        #expect(recents.keys.first?.shortcode == "s10")
        #expect(recents.keys.map(\.shortcode).filter { $0 == "s10" }.count == 1)
        #expect(recents.keys.last?.shortcode == "s4")
        #expect(stored.first == [Self.design.rawValue, "p", "s10"])
        #expect(StickerRecents(stored: stored).keys == recents.keys)
    }

    /// Recents shows only stickers a conversation's shelf holds: a pack of another room that is not offered here, and an
    /// image removed from its pack, are not shown; an entry that is not a key is dropped on reading.
    @Test func recentsShowsOnlyStickersOfferedHere() {
        // Arrange
        let here = Self.pack(Self.design, "p", usage: nil, ["wave", "cat"])
        let recents = StickerRecents(stored: [
            [Self.other.rawValue, "p", "wave"], [Self.design.rawValue, "p", "gone"], ["not a room", "p", "x"], [Self.design.rawValue, "p", "cat"],
        ])

        // Act
        let shown = recents.shown(on: StickerShelf(available: [here]))

        // Assert
        #expect(recents.keys.count == 3)
        #expect(shown.map(\.image.shortcode) == ["cat"])
    }

    /// A pack's images counted by usage: a pack naming none counts its images both ways.
    @Test func packCountsFollowUsage() {
        // Arrange
        let stickers = Self.pack(Self.design, "s", usage: [.sticker], ["a", "b"])
        let both = Self.pack(Self.design, "b", usage: nil, ["a", "b", "c"])

        // Act
        let counted = [StickerShelf.counts(of: stickers), StickerShelf.counts(of: both)]

        // Assert
        #expect(counted.map(\.stickers) == [2, 3])
        #expect(counted.map(\.emoji) == [0, 3])
    }
}
