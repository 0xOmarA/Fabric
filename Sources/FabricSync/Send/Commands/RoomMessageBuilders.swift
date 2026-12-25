package import FabricCore
internal import FabricJSON
package import FabricProtocol
internal import FabricStore
package import FabricWork

/// The send commands of a sticker and of a one-off location (DC 12.1 "send (text, emote, notice, location, poll,
/// sticker)"; `stickers.md`, `image_packs.md` "Sending stickers", `m.room.message$m.location.yaml`).
///
/// These are the only ways Fabric builds them: each sets its event type, its content and its `OutgoingKind`, so a
/// sticker is never recorded as a text send (the command's default kind is `message`) and a location renders as one.
/// Both carry the relation the composer would give a message in the same place (`MessageRelation`: a thread, a reply
/// in a thread or in the main timeline), so a sticker or location chosen while replying answers the message replied to.
/// The caller checks the account's capability first (ES 1.4.7: `AccountAction.sticker`, `.location`).
///
/// ```swift
/// let send = try SendRoomEventCommand.sticker(room: room, image: image, relation: .reply(to: event))
/// let place = try SendRoomEventCommand.location(room: room, geo: geo, body: "Location (51.5, -0.12)", relation: .none)
/// ```
extension SendRoomEventCommand {
    /// The `m.sticker` send of `image` from an image pack into `room`, related by `relation`: `body` the image's body
    /// or its shortcode, `info` the image's or an empty object, `url` the image's (`StickerContent(packImage:)`), and
    /// an empty `m.mentions`, since a sticker mentions no one.
    package static func sticker(
        room: RoomId, image: ImagePackImage, relation: MessageRelation, transaction: TransactionId = .generate()
    ) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        var content = relation.applied(to: Self.object(StickerContent(packImage: image).jsonValue()))
        content["m.mentions"] = MentionsContent().jsonValue()
        return SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try Self.type("m.sticker"), content: content, kind: .sticker,
            target: relation.target, thread: relation.sendThread)
    }

    /// The `m.room.message` send of a one-off location `geo` into `room`, related by `relation`: `msgtype` `m.location`,
    /// `body` the caller's description (localised, with the coordinates, so a client that cannot show locations still
    /// shows something useful), `geo_uri` the RFC 5870 text and an empty `m.mentions`.
    package static func location(room: RoomId, geo: GeoURI, body: String, relation: MessageRelation) throws(CommandSubmitFailure)
        -> SendRoomEventCommand
    {
        let message = RoomMessageContent(body: body, kind: .location(LocationMessage(geoUri: geo.text)), mentions: MentionsContent())
        return SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try Self.type("m.room.message"), content: relation.applied(to: Self.object(message.jsonValue())),
            kind: .location, target: relation.target, thread: relation.sendThread)
    }

    /// The event type `name`, which is always valid; a failure would be a broken invariant of this file, reported as a
    /// storage constraint like the composer's.
    private static func type(_ name: String) throws(CommandSubmitFailure) -> EventType {
        do throws(IdentifierError) {
            return try EventType(name)
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not a valid event type")))
        }
    }

    /// The members of an encoded content object (an empty object for any other value, which content types never encode).
    private static func object(_ value: JSONValue) -> JSONObject {
        if case .object(let object) = value { object } else { JSONObject(members: []) }
    }
}
