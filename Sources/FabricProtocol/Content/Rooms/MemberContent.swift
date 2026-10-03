package import FabricCore
package import FabricJSON

/// The content of an `m.room.member` state event.
///
/// `membership` defines the event and is strict. The display name keeps `null` apart from absent in the
/// extensions, so a content that said `"displayname": null` re-encodes as sent.
package struct MemberContent: JSONCodable, Sendable, Hashable {
    /// The membership state.
    package var membership: MembershipState
    /// The display name in this room.
    package var displayName: String?
    /// The avatar in this room.
    package var avatarUrl: MxcUri?
    /// Whether the invite was a direct-chat invite.
    package var isDirect: Bool?
    /// The user whose server authorised a restricted join.
    package var joinAuthorisedViaUsersServer: UserId?
    /// The reason given for a leave, kick, ban or invite.
    package var reason: String?
    /// The third-party invite this membership redeems.
    package var thirdPartyInvite: MemberThirdPartyInvite?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A member content.
    package init(
        membership: MembershipState,
        displayName: String? = nil,
        avatarUrl: MxcUri? = nil,
        isDirect: Bool? = nil,
        joinAuthorisedViaUsersServer: UserId? = nil,
        reason: String? = nil,
        thirdPartyInvite: MemberThirdPartyInvite? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.membership = membership
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.isDirect = isDirect
        self.joinAuthorisedViaUsersServer = joinAuthorisedViaUsersServer
        self.reason = reason
        self.thirdPartyInvite = thirdPartyInvite
        self.extensions = extensions
    }

    /// Decodes a member content; a missing `membership` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        membership = try fields.required("membership", as: MembershipState.self)
        displayName = fields.lenient("displayname", as: String.self)
        avatarUrl = fields.lenient("avatar_url", as: MxcUri.self)
        isDirect = fields.lenient("is_direct", as: Bool.self)
        joinAuthorisedViaUsersServer = fields.lenient("join_authorised_via_users_server", as: UserId.self)
        reason = fields.lenient("reason", as: String.self)
        thirdPartyInvite = fields.lenient("third_party_invite", as: MemberThirdPartyInvite.self)
        extensions = try fields.extensions()
    }

    /// Encodes the member content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("membership", membership)
        writer.writeIfPresent("displayname", displayName)
        writer.writeIfPresent("avatar_url", avatarUrl)
        writer.writeIfPresent("is_direct", isDirect)
        writer.writeIfPresent("join_authorised_via_users_server", joinAuthorisedViaUsersServer)
        writer.writeIfPresent("reason", reason)
        writer.writeIfPresent("third_party_invite", thirdPartyInvite)
        return writer.finish(extensions: extensions)
    }
}

/// The `third_party_invite` object of a member content.
package struct MemberThirdPartyInvite: JSONCodable, Sendable, Hashable {
    /// The display name of the invite.
    package var displayName: String
    /// The signed invite from the identity server.
    package var signed: SignedThirdPartyInvite
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A third-party invite reference.
    package init(displayName: String, signed: SignedThirdPartyInvite, extensions: JSONObject = JSONObject()) {
        self.displayName = displayName
        self.signed = signed
        self.extensions = extensions
    }

    /// Decodes the reference; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        displayName = try fields.required("display_name", as: String.self)
        signed = try fields.required("signed", as: SignedThirdPartyInvite.self)
        extensions = try fields.extensions()
    }

    /// Encodes the reference.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("display_name", displayName)
        writer.write("signed", signed)
        return writer.finish(extensions: extensions)
    }
}

/// The identity server's signed statement of a third-party invite (spec `signed_third_party_invite.yaml`).
package struct SignedThirdPartyInvite: JSONCodable, Sendable, Hashable {
    /// The invited user.
    package var mxid: UserId
    /// The signatures, as received: identity server name to key ID to signature.
    package var signatures: JSONValue
    /// The token of the invite.
    package var token: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A signed invite.
    package init(mxid: UserId, signatures: JSONValue, token: String, extensions: JSONObject = JSONObject()) {
        self.mxid = mxid
        self.signatures = signatures
        self.token = token
        self.extensions = extensions
    }

    /// Decodes a signed invite; all three members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        mxid = try fields.required("mxid", as: UserId.self)
        signatures = try fields.required("signatures", as: JSONValue.self)
        token = try fields.required("token", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the signed invite.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("mxid", mxid)
        writer.write("signatures", signatures)
        writer.write("token", token)
        return writer.finish(extensions: extensions)
    }
}

/// A `membership` value.
package enum MembershipState: OpenStringEnum {
    /// `invite`.
    case invite
    /// `join`.
    case join
    /// `knock`.
    case knock
    /// `leave`.
    case leave
    /// `ban`.
    case ban
    /// A membership a later spec adds.
    case unknown(String)

    /// The known membership states.
    package static var knownCases: [MembershipState] { [.invite, .join, .knock, .leave, .ban] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .invite: "invite"
        case .join: "join"
        case .knock: "knock"
        case .leave: "leave"
        case .ban: "ban"
        case .unknown(let value): value
        }
    }
}
