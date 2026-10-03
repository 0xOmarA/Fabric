package import FabricJSON

/// One specification version a server advertises: `v<major>.<minor>` with an optional patch.
package struct MatrixVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The major number.
    package let major: Int
    /// The minor number.
    package let minor: Int
    /// The patch number, when the server wrote one (`v1.11.1`).
    package let patch: Int?

    /// A version of the given numbers.
    package init(major: Int, minor: Int, patch: Int? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Parses `v1.11` or `v1.11.1`; the legacy `r0.6.1` spelling and anything else is not a version Fabric
    /// reasons about, so the result is `nil`.
    package init?(parsing text: String) {
        guard text.first == "v" else {
            return nil
        }
        let parts = text.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, (2...3).contains(numbers.count), let major = numbers.first else {
            return nil
        }
        self.init(major: major, minor: numbers[1], patch: numbers.dropFirst(2).first)
    }

    /// Orders by major, minor, then patch (an absent patch is the lowest).
    package static func < (lhs: MatrixVersion, rhs: MatrixVersion) -> Bool {
        guard (lhs.major, lhs.minor) == (rhs.major, rhs.minor) else {
            return (lhs.major, lhs.minor) < (rhs.major, rhs.minor)
        }
        switch (lhs.patch, rhs.patch) {
        case (nil, nil), (_?, nil): return false
        case (nil, _?): return true
        case let (left?, right?): return left < right
        }
    }

    /// The version as the server writes it.
    package var description: String {
        "v\(major).\(minor)" + (patch.map { ".\($0)" } ?? "")
    }
}

/// The `/versions` answer (`getVersions`): the specification versions the server implements and the
/// unstable features it advertises.
package struct SupportedVersions: JSONCodable, Sendable, Hashable {
    /// Every version string as sent, in server order (legacy `r0.x.y` spellings included).
    package let versions: [String]
    /// Unstable features by name; `true` means enabled.
    package let unstableFeatures: JSONMap<Bool>?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// Versions as a server would send them.
    package init(versions: [String], unstableFeatures: JSONMap<Bool>? = nil, extensions: JSONObject = JSONObject()) {
        self.versions = versions
        self.unstableFeatures = unstableFeatures
        self.extensions = extensions
    }

    /// Decodes the body of `GET /versions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        versions = try json.decode([String].self, at: "versions")
        unstableFeatures = try json.decodeOptional(JSONMap<Bool>.self, at: "unstable_features")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the body as `GET /versions` sends it.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "versions", value: versions.jsonValue()),
                unstableFeatures.map { JSONObject.Member(key: "unstable_features", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The advertised versions of the `v<major>.<minor>` spelling, in server order.
    package var parsed: [MatrixVersion] {
        versions.compactMap { MatrixVersion(parsing: $0) }
    }

    /// Whether the server advertises at least one `v1.x` version, the range Fabric speaks (v1.1 and later).
    package var advertisesSupportedVersion: Bool {
        parsed.contains { $0.major == 1 && $0.minor >= 1 }
    }

    /// Whether the server advertises `version` or a later one.
    package func advertises(atLeast version: MatrixVersion) -> Bool {
        parsed.contains { $0 >= version }
    }

    /// The media endpoints the server serves: authenticated ones from v1.11, legacy reads before.
    package var mediaEndpointGeneration: MediaEndpointGeneration {
        advertises(atLeast: MatrixVersion(major: 1, minor: 11)) ? .authenticated : .legacy
    }

    /// The keys this model reads.
    private static let modelledKeys: Set<JSONKey> = ["versions", "unstable_features"]
}
