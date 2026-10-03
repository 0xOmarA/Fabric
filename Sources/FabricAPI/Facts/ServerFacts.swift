package import FabricCore
package import FabricJSON

/// What Fabric knows about a homeserver's features. Persisted per account (the `edge` module, ES 6.3); a
/// failed refresh never overwrites a known value with a negative one (STARTUP-10).
package struct ServerFacts: Sendable, Equatable {
    /// `/versions`.
    package let versions: Knowledge<SupportedVersions>
    /// `/capabilities`, all nine capability kinds plus unknown ones kept raw.
    package let capabilities: Knowledge<ServerCapabilities>
    /// `/media/config` (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// `/auth_metadata`.
    package let authMetadata: Knowledge<AuthServerMetadata>
    /// Commit that last changed any field.
    package let refreshedAt: CommitSeq

    /// Facts as last observed.
    package init(
        versions: Knowledge<SupportedVersions>, capabilities: Knowledge<ServerCapabilities>,
        mediaConfig: Knowledge<MediaConfig>, authMetadata: Knowledge<AuthServerMetadata>, refreshedAt: CommitSeq
    ) {
        self.versions = versions
        self.capabilities = capabilities
        self.mediaConfig = mediaConfig
        self.authMetadata = authMetadata
        self.refreshedAt = refreshedAt
    }

    /// The media endpoints to use, derived from `versions` (C92).
    package var mediaEndpointGeneration: MediaEndpointGeneration {
        MediaEndpointGeneration(versions: versions)
    }
}

/// Which media endpoints to use; derived from `versions` (C92).
package enum MediaEndpointGeneration: Sendable, Hashable {
    /// The server advertises v1.11 or later: authenticated `/_matrix/client/v1/media/*` only.
    case authenticated
    /// The server advertises only versions before v1.11: legacy reads.
    case legacy
    /// `versions` is unknown (never fetched, offline first start): authenticated, and one legacy retry on
    /// `unrecognized`, which also records the generation.
    case unknown

    /// The generation implied by what is known about `/versions`.
    package init(versions: Knowledge<SupportedVersions>) {
        switch versions {
        case .known(let supported): self = supported.mediaEndpointGeneration
        case .confirmedAbsent, .unknown, .unavailable: self = .unknown
        }
    }
}

/// `/media/config`: what the server's media repository accepts.
package struct MediaConfig: JSONCodable, Sendable, Hashable {
    /// `m.upload.size`: the largest upload in bytes, when the server states one.
    package let uploadSize: Int64?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A media configuration.
    package init(uploadSize: Int64? = nil, extensions: JSONObject = JSONObject()) {
        self.uploadSize = uploadSize
        self.extensions = extensions
    }

    /// Decodes the body of `GET /media/config`.
    package init(json: JSONView) throws(JSONDecodingError) {
        uploadSize = try json.decodeOptional(Int64.self, at: "m.upload.size")
        extensions = try json.unmodelledMembers(except: ["m.upload.size"])
    }

    /// Encodes the body.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [uploadSize.map { JSONObject.Member(key: "m.upload.size", value: .number(JSONNumber($0))) }],
            extensions: extensions)
    }
}
