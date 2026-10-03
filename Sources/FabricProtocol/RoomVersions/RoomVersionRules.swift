/// What a known room version means for a client: the one place version-dependent behaviour is decided
/// (DC 6.6, 8.7, 9.7; spec `content/rooms/`).
///
/// Every rule is an enum, so a consumer switches over the case it depends on instead of comparing version
/// numbers; adding a version is one row here. The derived operations live in extensions: `redact(_:)`
/// (Redaction.swift), `powerLevels(from:creators:)` (PowerLevels.swift), `creators(createSender:content:)`
/// (RoomCreators.swift) and `validateStateContent(type:content:)` (StateContentValidation.swift).
///
/// ```swift
/// let rules = KnownRoomVersion.v12.rules
/// rules.creatorPrivilege == .aboveEveryInteger   // true
/// rules.powerLevelValues == .integersOnly        // true
/// ```
package struct RoomVersionRules: Sendable, Hashable {
    /// The version these rules belong to.
    package let version: KnownRoomVersion
    /// Which keys survive a redaction.
    package let redaction: RedactionAlgorithm
    /// Which JSON forms a power level value may take.
    package let powerLevelValues: PowerLevelValueRule
    /// Whether room creators stand above the power-level scale.
    package let creatorPrivilege: CreatorPrivilege
    /// The format of event IDs.
    package let eventIdFormat: EventIdFormat
    /// The format of room IDs.
    package let roomIdFormat: RoomIdFormat
    /// Where an `m.room.redaction` event names its target.
    package let redactsLocation: RedactsLocation
    /// Join rules and creation features the version supports (spec "Feature matrix").
    package let features: Set<RoomVersionFeature>

    /// The rules of `version`.
    init(version: KnownRoomVersion) {
        self.version = version
        redaction = Self.redaction(of: version)
        powerLevelValues =
            switch version {
            case .v1, .v2, .v3, .v4, .v5: .integersStringsAndFloats
            case .v6, .v7, .v8, .v9: .integersAndStrings
            case .v10, .v11, .v12: .integersOnly
            }
        creatorPrivilege = version >= .v12 ? .aboveEveryInteger : .powerLevelsOnly
        eventIdFormat =
            switch version {
            case .v1, .v2: .serverScoped
            case .v3: .referenceHashBase64
            case .v4, .v5, .v6, .v7, .v8, .v9, .v10, .v11, .v12: .referenceHashURLSafeBase64
            }
        roomIdFormat = version >= .v12 ? .createEventHash : .serverScoped
        redactsLocation = version >= .v11 ? .content : .topLevel
        features = Set(RoomVersionFeature.allCases.filter { version >= $0.introducedIn })
    }

    /// The redaction algorithm a version uses (the `v*-redactions` fragments it includes).
    private static func redaction(of version: KnownRoomVersion) -> RedactionAlgorithm {
        switch version {
        case .v1, .v2, .v3, .v4, .v5: .v1
        case .v6, .v7: .v6
        case .v8: .v8
        case .v9, .v10: .v9
        case .v11, .v12: .v11
        }
    }
}

/// The distinct redaction algorithms of v1.19, named after the first version that uses each.
package enum RedactionAlgorithm: Sendable, Hashable, CaseIterable {
    /// Versions 1 to 5: the original algorithm, `m.room.aliases` keeps `aliases`.
    case v1
    /// Versions 6 and 7: `m.room.aliases` loses its protection.
    case v6
    /// Version 8: `m.room.join_rules` also keeps `allow`.
    case v8
    /// Versions 9 and 10: `m.room.member` also keeps `join_authorised_via_users_server`.
    case v9
    /// Versions 11 and 12: top-level `origin`, `membership` and `prev_state` lose protection; create keeps all
    /// content, redaction keeps `redacts`, power levels keep `invite`, member keeps `third_party_invite.signed`.
    case v11
}

/// The JSON forms a power level value may take in a room version.
package enum PowerLevelValueRule: Sendable, Hashable {
    /// Versions 1 to 5: integers, integer strings and floats (truncated toward zero).
    case integersStringsAndFloats
    /// Versions 6 to 9: integers and integer strings (canonical JSON forbids floats).
    case integersAndStrings
    /// Versions 10 and later: integers only.
    case integersOnly
}

/// Whether room creators stand above the power-level scale.
package enum CreatorPrivilege: Sendable, Hashable {
    /// Versions 1 to 11: the creator is an ordinary user once power levels exist (100 while none exist).
    case powerLevelsOnly
    /// Version 12 (MSC4289): the create event's sender and `additional_creators` are above every integer
    /// and may not appear in `users`.
    case aboveEveryInteger
}

/// The format of event IDs in a room version.
package enum EventIdFormat: Sendable, Hashable {
    /// `$opaque:server` (versions 1 and 2).
    case serverScoped
    /// `$` plus the standard base64 reference hash (version 3).
    case referenceHashBase64
    /// `$` plus the URL-safe base64 reference hash (versions 4 and later).
    case referenceHashURLSafeBase64
}

/// The format of room IDs in a room version.
package enum RoomIdFormat: Sendable, Hashable {
    /// `!opaque:server` (versions 1 to 11).
    case serverScoped
    /// `!` plus the create event's reference hash, no server part (version 12).
    case createEventHash
}

/// Where an `m.room.redaction` event names the event it redacts.
package enum RedactsLocation: Sendable, Hashable {
    /// The top-level `redacts` property (versions 1 to 10).
    case topLevel
    /// `content.redacts` (versions 11 and later).
    case content
}

/// A feature of the spec's room version feature matrix.
package enum RoomVersionFeature: Sendable, Hashable, CaseIterable {
    /// The `knock` join rule and the knock membership (version 7 on).
    case knocking
    /// The `restricted` join rule (version 8 on).
    case restrictedJoinRule
    /// The `knock_restricted` join rule (version 10 on).
    case knockRestrictedJoinRule
    /// `additional_creators` in `m.room.create` (version 12 on).
    case additionalCreators

    /// The first version with the feature.
    var introducedIn: KnownRoomVersion {
        switch self {
        case .knocking: .v7
        case .restrictedJoinRule: .v8
        case .knockRestrictedJoinRule: .v10
        case .additionalCreators: .v12
        }
    }
}
