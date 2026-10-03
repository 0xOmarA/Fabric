package import FabricCore
package import FabricJSON

/// The version of a room as named by its `m.room.create` event (spec "Room Versions").
///
/// Room versions are opaque identifiers: a room of a version Fabric does not know is kept with its version
/// text verbatim (`unknown`), never mapped onto a known version, because its redaction algorithm and
/// power-level rules are unknown. Only `known` versions have `RoomVersionRules`; a consumer meeting an
/// unknown version decides explicitly what it can still do (DC 6.6, 9.7).
///
/// ```swift
/// let version = RoomVersion(try RoomVersionId("11"))
/// guard case .known(let known) = version else { ... }
/// let redacted = try known.rules.redact(eventView)
/// ```
package enum RoomVersion: Sendable, Hashable {
    /// One of the versions 1 to 12 of Matrix v1.19.
    case known(KnownRoomVersion)
    /// A version this build does not know, kept verbatim.
    case unknown(RoomVersionId)

    /// The version named by `id`; the text is compared by bytes, so only the exact strings `1` to `12` are
    /// known (`01` or `1.0` are other, unknown versions).
    package init(_ id: RoomVersionId) {
        self = KnownRoomVersion.allCases.first { $0.rawValue.utf8.elementsEqual(id.rawValue.utf8) }.map(RoomVersion.known) ?? .unknown(id)
    }

    /// The version text as it appears on the wire.
    package var rawValue: String {
        switch self {
        case .known(let version): version.rawValue
        case .unknown(let id): id.rawValue
        }
    }

    /// The version of a room whose `m.room.create` content has no `room_version`: version 1 (spec
    /// `m.room.create`, "Defaults to "1" if the key does not exist").
    package static let implied = RoomVersion.known(.v1)
}

/// Room versions decode from and encode to their version string, unknown ones verbatim.
extension RoomVersion: JSONCodable {
    /// Decodes a version string through `RoomVersionId`'s validation.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try RoomVersionId(json: json))
    }

    /// The version string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// The room versions of Matrix v1.19 (`content/rooms/v1.md` to `v12.md`).
package enum KnownRoomVersion: String, Sendable, Hashable, CaseIterable, Comparable {
    /// Version 1: the initial version.
    case v1 = "1"
    /// Version 2: state resolution v2.
    case v2 = "2"
    /// Version 3: event IDs are reference hashes.
    case v3 = "3"
    /// Version 4: URL-safe base64 event IDs.
    case v4 = "4"
    /// Version 5: signing-key validity periods.
    case v5 = "5"
    /// Version 6: canonical JSON enforced, `m.room.aliases` loses its redaction protection.
    case v6 = "6"
    /// Version 7: knocking.
    case v7 = "7"
    /// Version 8: the `restricted` join rule; `allow` survives redaction.
    case v8 = "8"
    /// Version 9: `join_authorised_via_users_server` survives redaction.
    case v9 = "9"
    /// Version 10: integer-only power levels and `knock_restricted`.
    case v10 = "10"
    /// Version 11: the clarified redaction algorithm; `redacts` moves into content.
    case v11 = "11"
    /// Version 12: room IDs are create-event hashes; creators are above every power level.
    case v12 = "12"

    /// The rules this version imposes on clients (`RoomVersionRules`).
    package var rules: RoomVersionRules {
        RoomVersionRules(version: self)
    }

    /// Orders by the version number, so `rules` can state "from version N on" as a comparison.
    package static func < (lhs: KnownRoomVersion, rhs: KnownRoomVersion) -> Bool {
        lhs.number < rhs.number
    }

    /// The version number.
    private var number: Int {
        switch self {
        case .v1: 1
        case .v2: 2
        case .v3: 3
        case .v4: 4
        case .v5: 5
        case .v6: 6
        case .v7: 7
        case .v8: 8
        case .v9: 9
        case .v10: 10
        case .v11: 11
        case .v12: 12
        }
    }
}
