import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import Testing

/// The slug that tells two packs' identical shortcodes apart follows the pack's resolved name (`image_packs.md`, emote
/// picker suggestions; `m.room.image_pack.yaml`: a pack without a display name takes its room's).
struct ImagePackSlugTests {
    /// Two packs without display names in rooms named "Party Room" and "Cat Café" disambiguate a shared shortcode by
    /// their rooms' names; a pack of a room known only by its ID falls back to its state key.
    @Test func slugFallsBackToRoomName() throws {
        // Arrange
        let party = try Self.pack("p", name: .room(.named(UserText("Party Room"))))
        let cats = try Self.pack("c", name: .room(.named(UserText("Cat Café"))))
        let bare = try Self.pack("bare_key", name: .room(.roomId(try RoomId("!r:example.org"))))

        // Act
        let found = ImagePackSuggestions.matching("wave", in: [party, cats, bare], as: .emoticon)

        // Assert
        #expect(found.map(\.displayText) == ["wave/party_room", "wave/cat_caf", "wave/bare_key"])
    }

    /// A pack named `name` under `key` holding the one image `wave`.
    static func pack(_ key: String, name: ImagePackName) throws -> ImagePack {
        ImagePack(
            id: ImagePackID(room: try RoomId("!packs:example.org"), stateKey: key), source: .thisRoom, name: name, attribution: nil, avatar: nil,
            usage: nil, images: [ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://example.org/\(key)"))])
    }
}
