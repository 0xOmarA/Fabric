import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Testing

/// The headless builders of a sticker and a location send (R083, R084; `stickers.md`, `image_packs.md` "Sending
/// stickers", `m.room.message$m.location.yaml`) and the relation builder they share with composer text (R021, R086):
/// each sets its event type, its content and its kind, so neither is ever recorded as a text send.
struct RoomMessageBuildersTests {
    /// The room.
    static let room = try! RoomId("!builders:example.org")
    /// A thread's root.
    static let root = try! EventId("$root")
    /// The thread's latest message.
    static let latest = try! EventId("$latest")
    /// A message replied to.
    static let target = try! EventId("$target")
    /// A pack image's URI.
    static let url = try! MxcUri("mxc://example.org/sticker")

    /// A pack image with a body and info sends `m.sticker` of kind `sticker`: the image's body, info and url, an empty
    /// `m.mentions`, and the thread relation it is placed with.
    @Test func stickerCommandIsAStickerOfThePackImageInItsThread() throws {
        // Arrange
        let info = try MediaInfo(json: JSONDocument.parse(Array(#"{"w":64,"h":64,"mimetype":"image/png"}"#.utf8)).root)
        let image = ImagePackImage(shortcode: "wave", url: Self.url, body: "Waving hand", info: info)

        // Act
        let send = try SendRoomEventCommand.sticker(room: Self.room, image: image, relation: .thread(root: Self.root, fallback: Self.latest))

        // Assert
        #expect(send.eventType.rawValue == "m.sticker")
        #expect(send.kind == .sticker)
        #expect(send.content["body"] == "Waving hand")
        #expect(send.content["url"] == "mxc://example.org/sticker")
        guard case .object(let sent)? = send.content["info"] else {
            Issue.record("the sticker has no info")
            return
        }
        #expect(Set(sent.members.map(\.key.rawValue)) == ["w", "h", "mimetype"])
        #expect(sent["w"] == 64)
        #expect(sent["mimetype"] == "image/png")
        #expect(send.content["m.mentions"] == .object(JSONObject()))
        #expect(
            send.content["m.relates_to"]
                == ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$latest"]])
        #expect(send.thread == .thread(root: Self.root))
    }

    /// An image without a body (or with an empty one) is sent under its shortcode, and without info with an empty
    /// object; a sticker chosen while replying answers the message.
    @Test func stickerWithoutBodyOrInfoUsesTheShortcodeAndAnEmptyInfo() throws {
        // Arrange
        let bare = ImagePackImage(shortcode: "wave", url: Self.url)
        let empty = ImagePackImage(shortcode: "smile", url: Self.url, body: "")

        // Act
        let first = try SendRoomEventCommand.sticker(room: Self.room, image: bare, relation: .reply(to: Self.target))
        let second = try SendRoomEventCommand.sticker(room: Self.room, image: empty, relation: .none)

        // Assert
        #expect(first.content["body"] == "wave")
        #expect(first.content["info"] == .object(JSONObject()))
        #expect(first.content["m.relates_to"] == ["m.in_reply_to": ["event_id": "$target"]])
        #expect(first.target == .event(Self.target))
        #expect(second.content["body"] == "smile")
        #expect(second.content["m.relates_to"] == nil)
    }

    /// A location is an `m.room.message` of kind `location` with the schema's fields: `msgtype` `m.location`, a non-empty
    /// `body` and a `geo_uri` starting `geo:`.
    @Test func locationCommandCarriesTheSchemasFields() throws {
        // Arrange
        let geo = try GeoURI(latitude: 51.500_7, longitude: -0.124_6, altitude: .unstated, uncertainty: .meters(35))

        // Act
        let send = try SendRoomEventCommand.location(room: Self.room, geo: geo, body: "Location (51.5007, -0.1246)", relation: .none)

        // Assert
        #expect(send.eventType.rawValue == "m.room.message")
        #expect(send.kind == .location)
        #expect(send.content["msgtype"] == "m.location")
        #expect(send.content["body"] == "Location (51.5007, -0.1246)")
        #expect(send.content["geo_uri"] == "geo:51.5007,-0.1246;u=35")
        #expect(send.content["m.mentions"] == .object(JSONObject()))
        #expect(send.thread == .main)
    }

    /// The four relations: none, a main-timeline reply, the thread's plain form falling back to its latest message, and
    /// a real reply within a thread.
    @Test func placementsResolveToTheSpecsRelations() {
        // Arrange
        let placements: [MessagePlacement] = [
            .main, .reply(to: Self.target, .main), .thread(root: Self.root), .reply(to: Self.root, .thread(root: Self.root)),
            .reply(to: Self.target, .thread(root: Self.root)),
        ]

        // Act
        let relations = placements.map { $0.relation(fallback: .latest(Self.latest)) }

        // Assert
        #expect(
            relations == [
                .none, .reply(to: Self.target), .thread(root: Self.root, fallback: Self.latest), .thread(root: Self.root, fallback: Self.latest),
                .threadReply(root: Self.root, to: Self.target),
            ])
        #expect(relations.map(\.relatesTo) == [
            nil, ["m.in_reply_to": ["event_id": "$target"]],
            ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$latest"]],
            ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$latest"]],
            ["m.in_reply_to": ["event_id": "$target"], "rel_type": "m.thread", "event_id": "$root", "is_falling_back": false],
        ])
    }
}
