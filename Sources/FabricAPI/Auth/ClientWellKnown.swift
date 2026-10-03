package import FabricJSON

/// The `/.well-known/matrix/client` document (`getWellknown`): where the homeserver and, optionally, an
/// identity server live. Extra keys (namespaced by their Java package name) stay in `extensions`.
package struct ClientWellKnown: JSONCodable, Sendable, Hashable {
    /// The homeserver base URL, as written (`m.homeserver.base_url`); validated by discovery, not here, so
    /// a document with a bad URL decodes and the discovery machine reports the specific problem.
    package let homeserverBaseURL: String
    /// The identity server base URL (`m.identity_server.base_url`), when declared.
    package let identityServerBaseURL: String?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// A document.
    package init(homeserverBaseURL: String, identityServerBaseURL: String? = nil, extensions: JSONObject = JSONObject()) {
        self.homeserverBaseURL = homeserverBaseURL
        self.identityServerBaseURL = identityServerBaseURL
        self.extensions = extensions
    }

    /// Decodes the document; a missing `m.homeserver` or `base_url` fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        let homeserver = try json.member("m.homeserver")
        do {
            homeserverBaseURL = try homeserver.decode(String.self, at: "base_url")
        } catch {
            throw error.prefixed(with: .key("m.homeserver"))
        }
        let identity = try json.decodeOptional(BaseURLObject.self, at: "m.identity_server")
        identityServerBaseURL = identity?.baseURL
        extensions = try json.unmodelledMembers(except: ["m.homeserver", "m.identity_server"])
    }

    /// Encodes the document.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "m.homeserver", value: BaseURLObject(baseURL: homeserverBaseURL).jsonValue()),
                identityServerBaseURL.map {
                    JSONObject.Member(key: "m.identity_server", value: BaseURLObject(baseURL: $0).jsonValue())
                },
            ], extensions: extensions)
    }
}

/// The `{"base_url": ...}` object of the well-known document.
private struct BaseURLObject: JSONCodable {
    /// The base URL text.
    let baseURL: String

    /// An object of `baseURL`.
    init(baseURL: String) {
        self.baseURL = baseURL
    }

    /// Decodes the object.
    init(json: JSONView) throws(JSONDecodingError) {
        baseURL = try json.decode(String.self, at: "base_url")
    }

    /// Encodes the object.
    func jsonValue() -> JSONValue {
        .object(JSONObject(members: [JSONObject.Member(key: "base_url", value: .string(baseURL))]))
    }
}
