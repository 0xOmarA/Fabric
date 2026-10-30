package import FabricAPI
package import FabricJSON

/// An edit of `m.identity_server` (DC 13.3; client-server-api "Identity server account data"): the user's choice, never
/// a default Fabric fell back to ("Clients SHOULD NOT update the account data with the default identity server"). The
/// spec says a client that offers a way to set the identity server "MUST update the value of `m.identity_server`
/// accordingly", so the identity question's answer and Settings' choice are written here and the user's other clients
/// follow (owner decision 8).
package enum IdentityServerPatch: Sendable, Hashable, JSONCodable {
    /// Uses `server`: `base_url` is its URL text.
    case use(IdentityServerURL)
    /// Uses no identity server: `"base_url": null`.
    case disable

    /// Decodes `["use", url]` or `["disable"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "identityServerPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("use", 1): self = .use(try IdentityServerURL(json: tagged.parts[0]))
        case ("disable", 0): self = .disable
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["use", url]` or `["disable"]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .use(let server): ["use", server.jsonValue()]
        case .disable: ["disable"]
        }
    }
}

/// An edit of `m.accepted_terms` (DC 13.3; identity-service-api.md "Terms of service": "The terms the user has just
/// accepted are appended to `m.accepted_terms`"): the policy URLs the user accepted at an identity server, appended to
/// `accepted` once each, every other member and earlier URL kept.
package enum AcceptedTermsPatch: Sendable, Hashable, JSONCodable {
    /// Appends each of these URLs that `accepted` does not list yet, in this order.
    case accept([String])

    /// Decodes `["accept", [url, ...]]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "acceptedTermsPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("accept", 1): self = .accept(try [String](json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["accept", [url, ...]]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .accept(let urls): ["accept", .array(urls.map(JSONValue.string))]
        }
    }
}
