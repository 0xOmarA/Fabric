package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// One room-administration request the user made (DC 12.1 `sync.roomAdmin`): publish or remove an alias, list a
/// room in the public directory or take it out, report an event, a room or a user, upgrade a room, or invite
/// someone by an email address or phone number.
///
/// Each runs once as an intent that is independent of every lane, because none of them is part of the room's
/// send order. The command carries everything the request needs, so a restart or a handover issues the same
/// request.
///
/// ```swift
/// let command = try Command(RoomAdminCommand(.publishAlias(alias, room: room)), lane: .independent, origin: .ui)
/// ```
package struct RoomAdminCommand: CommandPayload {
    /// `sync.roomAdmin`.
    package static let kind = CommandKindID("sync.roomAdmin")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What to do.
    package let action: RoomAdminAction

    /// A command for `action`.
    package init(_ action: RoomAdminAction) {
        self.action = action
    }

    /// Decodes `{"action"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        action = try RoomAdminAction(json: try json.member("action"))
    }

    /// Encodes `{"action"}`.
    package func jsonValue() -> JSONValue {
        ["action": action.jsonValue()]
    }
}

/// The request of a `RoomAdminCommand`.
///
/// JSON form `{"do": "<case>", ...}`; the members follow the case.
package enum RoomAdminAction: Sendable, Hashable, JSONCodable {
    /// Points `alias` at `room` (`PUT /directory/room/{alias}`).
    case publishAlias(RoomAlias, room: RoomId)
    /// Removes `alias`, which points at `room` (`DELETE /directory/room/{alias}`).
    case removeAlias(RoomAlias, room: RoomId)
    /// Lists `room` in the server's public directory, or takes it out (`PUT /directory/list/room/{roomId}`).
    case setDirectoryVisibility(RoomId, DirectoryVisibility)
    /// Reports one event to the server's administrators; the reason is optional for events.
    case reportEvent(RoomId, EventId, reason: StatedReason)
    /// Reports a whole room; the specification requires a reason text.
    case reportRoom(RoomId, reason: String)
    /// Reports a user; the specification requires a reason text.
    case reportUser(UserId, reason: String)
    /// Replaces `room` by a new one of room version `version`, with these additional creators when the version
    /// has any (`POST /rooms/{roomId}/upgrade`).
    case upgradeRoom(RoomId, version: String, additionalCreators: [UserId])
    /// Invites the person behind a third-party identifier to `room` (`POST /rooms/{roomId}/invite`).
    case inviteByThirdParty(RoomId, ThirdPartyInvitee)

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "do") {
        case "publishAlias": self = .publishAlias(try json.decode(RoomAlias.self, at: "alias"), room: try json.decode(RoomId.self, at: "room"))
        case "removeAlias": self = .removeAlias(try json.decode(RoomAlias.self, at: "alias"), room: try json.decode(RoomId.self, at: "room"))
        case "setDirectoryVisibility":
            self = .setDirectoryVisibility(try json.decode(RoomId.self, at: "room"), try json.decode(DirectoryVisibility.self, at: "visibility"))
        case "reportEvent":
            self = .reportEvent(
                try json.decode(RoomId.self, at: "room"), try json.decode(EventId.self, at: "event"),
                reason: try json.decode(StatedReason.self, at: "reason"))
        case "reportRoom": self = .reportRoom(try json.decode(RoomId.self, at: "room"), reason: try json.decode(String.self, at: "reason"))
        case "reportUser": self = .reportUser(try json.decode(UserId.self, at: "user"), reason: try json.decode(String.self, at: "reason"))
        case "upgradeRoom":
            self = .upgradeRoom(
                try json.decode(RoomId.self, at: "room"), version: try json.decode(String.self, at: "version"),
                additionalCreators: try json.decode([UserId].self, at: "creators"))
        case "inviteByThirdParty":
            self = .inviteByThirdParty(try json.decode(RoomId.self, at: "room"), try json.decode(ThirdPartyInvitee.self, at: "invitee"))
        default: throw SendText.violation("sync.roomAdmin.do")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .publishAlias(let alias, let room): ["do": "publishAlias", "alias": alias.jsonValue(), "room": room.jsonValue()]
        case .removeAlias(let alias, let room): ["do": "removeAlias", "alias": alias.jsonValue(), "room": room.jsonValue()]
        case .setDirectoryVisibility(let room, let visibility):
            ["do": "setDirectoryVisibility", "room": room.jsonValue(), "visibility": visibility.jsonValue()]
        case .reportEvent(let room, let event, let reason):
            ["do": "reportEvent", "room": room.jsonValue(), "event": event.jsonValue(), "reason": reason.jsonValue()]
        case .reportRoom(let room, let reason): ["do": "reportRoom", "room": room.jsonValue(), "reason": .string(reason)]
        case .reportUser(let user, let reason): ["do": "reportUser", "user": user.jsonValue(), "reason": .string(reason)]
        case .upgradeRoom(let room, let version, let creators):
            ["do": "upgradeRoom", "room": room.jsonValue(), "version": .string(version), "creators": .array(creators.map { $0.jsonValue() })]
        case .inviteByThirdParty(let room, let invitee): ["do": "inviteByThirdParty", "room": room.jsonValue(), "invitee": invitee.jsonValue()]
        }
    }

    /// The room whose upgrade is asked for, `nil` for every other action.
    var upgradedRoom: RoomId? {
        switch self {
        case .upgradeRoom(let room, _, _): room
        case .publishAlias, .removeAlias, .setDirectoryVisibility, .reportEvent, .reportRoom, .reportUser, .inviteByThirdParty: nil
        }
    }
}

/// Whether a room is listed in its server's public directory.
package enum DirectoryVisibility: String, Sendable, Hashable, JSONCodable {
    /// Listed.
    case listed = "public"
    /// Not listed.
    case unlisted = "private"

    /// Decodes `"public"` or `"private"`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let visibility = DirectoryVisibility(rawValue: try json.string()) else {
            throw SendText.violation("sync.roomAdmin.visibility")
        }
        self = visibility
    }

    /// Encodes the wire word.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// The person a third-party invitation is for, and the identity server that vouches for the address
/// (`third_party_membership.yaml`, `invite_3pid.yaml`).
///
/// It holds no token: the identity server's `id_access_token` comes from the account's identity session when the
/// request is made (EI 1.37), so the command, the intent and the store never hold it. JSON form
/// `{"server": url, "medium", "address"}`; a payload of an earlier build named the server by its host, read as
/// `https://` that host, and carried a `token`, which is never read.
package struct ThirdPartyInvitee: Sendable, Hashable, JSONCodable {
    /// The identity server the address was looked up at.
    package let identityServer: IdentityServerURL
    /// The address.
    package let address: ThreePidAddress

    /// An invitee at `address`, looked up at `identityServer`.
    package init(identityServer: IdentityServerURL, address: ThreePidAddress) {
        self.identityServer = identityServer
        self.address = address
    }

    /// Decodes `{"server", "medium", "address"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let server = try json.decode(String.self, at: "server")
        guard let url = try? IdentityServerURL(validating: server.contains("://") ? server : "https://" + server) else {
            throw SendText.violation("sync.roomAdmin.invitee.server")
        }
        identityServer = url
        let text = try json.decode(String.self, at: "address")
        let parsed: ThreePidAddress?
        switch try json.decode(String.self, at: "medium") {
        case ThreePidMedium.email.rawValue: parsed = try? ThreePidAddress(email: text)
        case ThreePidMedium.msisdn.rawValue: parsed = try? ThreePidAddress(phone: text)
        default: parsed = nil
        }
        guard let parsed else {
            throw SendText.violation("sync.roomAdmin.invitee.address")
        }
        address = parsed
    }

    /// Encodes `{"server", "medium", "address"}`.
    package func jsonValue() -> JSONValue {
        ["server": identityServer.jsonValue(), "medium": .string(address.medium.rawValue), "address": .string(address.address)]
    }

    /// The `invite_3pid` object of the request, with the identity session's `credentials`.
    func request(with credentials: IdentityServerCredentials) -> Invite3pid {
        Invite3pid(idServer: credentials.idServer, idAccessToken: credentials.token, medium: address.medium.rawValue, address: address.address)
    }
}
