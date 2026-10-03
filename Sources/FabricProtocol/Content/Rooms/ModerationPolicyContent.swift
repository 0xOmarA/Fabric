package import FabricJSON

/// The content of an `m.room.policy` state event (spec `policy_servers.md`).
package struct RoomPolicyContent: JSONCodable, Sendable, Hashable {
    /// The policy server's name; empty or absent disables the policy server.
    package var via: String
    /// The policy server's public keys by algorithm.
    package var publicKeys: PolicyPublicKeys
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A room policy.
    package init(via: String, publicKeys: PolicyPublicKeys, extensions: JSONObject = JSONObject()) {
        self.via = via
        self.publicKeys = publicKeys
        self.extensions = extensions
    }

    /// Decodes a room policy; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        via = try fields.required("via", as: String.self)
        publicKeys = try fields.required("public_keys", as: PolicyPublicKeys.self)
        extensions = try fields.extensions()
    }

    /// Encodes the room policy.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("via", via)
        writer.write("public_keys", publicKeys)
        return writer.finish(extensions: extensions)
    }
}

/// The `public_keys` object of a room policy.
package struct PolicyPublicKeys: JSONCodable, Sendable, Hashable {
    /// The Ed25519 key as unpadded Base64.
    package var ed25519: String
    /// Keys of other algorithms, kept verbatim.
    package var extensions: JSONObject

    /// A key set.
    package init(ed25519: String, extensions: JSONObject = JSONObject()) {
        self.ed25519 = ed25519
        self.extensions = extensions
    }

    /// Decodes a key set; `ed25519` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        ed25519 = try fields.required("ed25519", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the key set.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("ed25519", ed25519)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.policy.rule.user`, `m.policy.rule.room` or `m.policy.rule.server` state event
/// (spec `moderation_policies.md`).
package struct PolicyRuleContent: JSONCodable, Sendable, Hashable {
    /// The entity the rule applies to, possibly a glob.
    package var entity: String
    /// What to do about the entity.
    package var recommendation: PolicyRecommendation
    /// Why the rule exists.
    package var reason: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A policy rule.
    package init(
        entity: String, recommendation: PolicyRecommendation, reason: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.entity = entity
        self.recommendation = recommendation
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes a policy rule; `entity` and `recommendation` are required, since a removed rule has an
    /// empty content.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        entity = try fields.required("entity", as: String.self)
        recommendation = try fields.required("recommendation", as: PolicyRecommendation.self)
        reason = fields.lenient("reason", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the policy rule.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("entity", entity)
        writer.write("recommendation", recommendation)
        writer.writeIfPresent("reason", reason)
        return writer.finish(extensions: extensions)
    }
}

/// A policy rule `recommendation`.
package enum PolicyRecommendation: OpenStringEnum {
    /// `m.ban`.
    case ban
    /// `m.takedown`, the stable name of the takedown recommendation.
    case takedown
    /// A recommendation Fabric does not know, such as `org.matrix.mjolnir.ban`.
    case unknown(String)

    /// The known recommendations.
    package static var knownCases: [PolicyRecommendation] { [.ban, .takedown] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .ban: "m.ban"
        case .takedown: "m.takedown"
        case .unknown(let value): value
        }
    }
}

/// The kind of entity a policy rule event targets, taken from its event type.
package enum PolicyRuleTarget: Sendable, Hashable {
    /// `m.policy.rule.user`.
    case user
    /// `m.policy.rule.room`.
    case room
    /// `m.policy.rule.server`.
    case server
}
