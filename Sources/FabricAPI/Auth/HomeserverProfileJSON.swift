package import FabricJSON

/// A profile persists as `{"base_url", "identity_server"?, "versions", "auth"}` (C58: later starts need no
/// network), with `auth` as `{"kind": "oauth", "metadata", "legacy"?}` or `{"kind": "legacy", "flows"}`.
extension HomeserverProfile: JSONCodable {
    /// Decodes the persisted form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let identity = try json.decodeOptional(HomeserverURL.self, at: "identity_server")
        self.init(
            baseURL: try json.decode(HomeserverURL.self, at: "base_url"),
            identityServer: identity.map(IdentityServerChoice.declared) ?? .none,
            versions: try json.decode(SupportedVersions.self, at: "versions"),
            auth: try json.decode(AuthenticationOptions.self, at: "auth"))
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
