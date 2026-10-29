package import FabricJSON
internal import FabricCore
internal import os

/// A profile persists as `{"base_url", "identity_server"?, "versions", "auth"}` (C58: later starts need no
/// network), with `auth` as `{"kind": "oauth", "metadata", "legacy"?}` or `{"kind": "legacy", "flows"}`, and
/// `identity_server` as the identity server's `https` URL text.
extension HomeserverProfile: JSONCodable {
    /// Decodes the persisted form. An `identity_server` that is not a valid identity server URL now (the
    /// `{"kind", "url"}` form earlier builds wrote, an `http` URL, a malformed text) reads as `.none` and is logged,
    /// never failing the profile: the account keeps signing in, and only its identity features lose the default
    /// identity server until `m.identity_server` names one (ES 1.2.8).
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            baseURL: try json.decode(HomeserverURL.self, at: "base_url"),
            identityServer: Self.identityServer(in: json),
            versions: try json.decode(SupportedVersions.self, at: "versions"),
            auth: try json.decode(AuthenticationOptions.self, at: "auth"))
    }

    /// The stored identity server, `.none` when absent or no longer valid.
    private static func identityServer(in json: JSONView) -> IdentityServerChoice {
        guard let stored = json["identity_server"] else {
            return .none
        }
        do {
            return .declared(try IdentityServerURL(json: stored))
        } catch {
            Log.identity.notice("stored profile: identity server dropped: \(String(describing: error.failure), privacy: .public)")
            return .none
        }
    }

    /// Encodes the persisted form.
    package func jsonValue() -> JSONValue {
        let identity: JSONObject.Member? =
            switch identityServer {
            case .none: nil
            case .declared(let url): JSONObject.Member(key: "identity_server", value: url.jsonValue())
            }
        return JSONObject.assembled(
            [
                JSONObject.Member(key: "base_url", value: baseURL.jsonValue()), identity,
                JSONObject.Member(key: "versions", value: versions.jsonValue()),
                JSONObject.Member(key: "auth", value: auth.jsonValue()),
            ], extensions: JSONObject())
    }
}

/// The persisted form of the sign-in methods.
extension AuthenticationOptions: JSONCodable {
    /// Decodes `{"kind": "oauth" | "legacy", ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let kind = try json.decode(String.self, at: "kind")
        switch kind {
        case "oauth":
            let metadata = try json.decode(AuthServerMetadata.self, at: "metadata")
            let flows = try json.decodeOptional(LoginFlows.self, at: "legacy")
            self = .oauth(metadata, legacy: flows.map(LegacyFlowsAvailability.flows) ?? .none)
        case "legacy":
            self = .legacy(try json.decode(LoginFlows.self, at: "flows"))
        default:
            throw JSONDecodingError(
                path: [.key("kind")], failure: .constraint(JSONConstraintViolation(rule: "authenticationOptions.kind")))
        }
    }

    /// Encodes the persisted form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .oauth(let metadata, let legacy):
            let flows: JSONObject.Member? =
                switch legacy {
                case .none: nil
                case .flows(let flows): JSONObject.Member(key: "legacy", value: flows.jsonValue())
                }
            return JSONObject.assembled(
                [
                    JSONObject.Member(key: "kind", value: "oauth"), JSONObject.Member(key: "metadata", value: metadata.jsonValue()),
                    flows,
                ], extensions: JSONObject())
        case .legacy(let flows):
            return JSONObject.assembled(
                [JSONObject.Member(key: "kind", value: "legacy"), JSONObject.Member(key: "flows", value: flows.jsonValue())],
                extensions: JSONObject())
        }
    }
}
