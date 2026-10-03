package import FabricJSON

/// The content of an `m.room.power_levels` state event.
///
/// Levels are kept as the JSON the sender wrote. Room versions 1 to 9 accept integers written as strings,
/// and from version 12 the room creators have no level at all, so reading a level as a number is the job
/// of `RoomVersionRules`, which knows the version; this type only keeps every member and its exact bytes.
package struct PowerLevelsContent: JSONCodable, Sendable, Hashable {
    /// The level needed to ban.
    package var ban: JSONValue?
    /// The level needed to send each event type; an object of event type to level.
    package var events: JSONObject?
    /// The default level to send message events.
    package var eventsDefault: JSONValue?
    /// The level needed to invite.
    package var invite: JSONValue?
    /// The level needed to kick.
    package var kick: JSONValue?
    /// The level needed to redact other users' events.
    package var redact: JSONValue?
    /// The default level to send state events.
    package var stateDefault: JSONValue?
    /// The level of each user; an object of user ID to level.
    package var users: JSONObject?
    /// The level of users not listed in `users`.
    package var usersDefault: JSONValue?
    /// The levels needed for notification kinds, such as `room`; an object of kind to level.
    package var notifications: JSONObject?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A power-levels content.
    package init(
        ban: JSONValue? = nil,
        events: JSONObject? = nil,
        eventsDefault: JSONValue? = nil,
        invite: JSONValue? = nil,
        kick: JSONValue? = nil,
        redact: JSONValue? = nil,
        stateDefault: JSONValue? = nil,
        users: JSONObject? = nil,
        usersDefault: JSONValue? = nil,
        notifications: JSONObject? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.ban = ban
        self.events = events
        self.eventsDefault = eventsDefault
        self.invite = invite
        self.kick = kick
        self.redact = redact
        self.stateDefault = stateDefault
        self.users = users
        self.usersDefault = usersDefault
        self.notifications = notifications
        self.extensions = extensions
    }

    /// Decodes a power-levels content; a member that is not of the expected JSON kind stays in the
    /// extensions and counts as absent.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        ban = fields.lenient("ban", as: JSONValue.self)
        events = fields.lenient("events", as: JSONObject.self)
        eventsDefault = fields.lenient("events_default", as: JSONValue.self)
        invite = fields.lenient("invite", as: JSONValue.self)
        kick = fields.lenient("kick", as: JSONValue.self)
        redact = fields.lenient("redact", as: JSONValue.self)
        stateDefault = fields.lenient("state_default", as: JSONValue.self)
        users = fields.lenient("users", as: JSONObject.self)
        usersDefault = fields.lenient("users_default", as: JSONValue.self)
        notifications = fields.lenient("notifications", as: JSONObject.self)
        extensions = try fields.extensions()
    }

    /// Encodes the power-levels content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("ban", ban)
        writer.writeIfPresent("events", events)
        writer.writeIfPresent("events_default", eventsDefault)
        writer.writeIfPresent("invite", invite)
        writer.writeIfPresent("kick", kick)
        writer.writeIfPresent("redact", redact)
        writer.writeIfPresent("state_default", stateDefault)
        writer.writeIfPresent("users", users)
        writer.writeIfPresent("users_default", usersDefault)
        writer.writeIfPresent("notifications", notifications)
        return writer.finish(extensions: extensions)
    }
}
