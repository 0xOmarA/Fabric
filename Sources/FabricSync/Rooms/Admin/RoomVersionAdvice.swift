package import FabricAPI
package import FabricCore
package import FabricProtocol

/// The room versions the account's server offers (`m.room_versions`, `capabilities.yaml`), with the spec's reading of
/// its absence (client-server `_index.md` "Room versions": "When this capability is not listed, clients should use
/// `"1"` as the default and only stable `available` room version").
///
/// ```swift
/// guard case .known(let versions) = ServerRoomVersions.from(facts.capabilities) else { return .unknown }
/// let stable = versions.isStable(.known(.v11))
/// ```
package enum ServerRoomVersions: Sendable, Equatable {
    /// The server's capability.
    case advertised(RoomVersionsCapability)
    /// The server lists no `m.room_versions`, or serves no `/capabilities`: version 1 is the default and the only
    /// available and stable version.
    case specDefault

    /// The versions the stored capabilities imply: unknown while they were never read or the read failed; a server that
    /// answered without the capability, or that confirmed it serves no `/capabilities`, offers the spec default.
    package static func from(_ capabilities: Knowledge<ServerCapabilities>) -> Knowledge<ServerRoomVersions> {
        switch capabilities {
        case .known(let known): .known(known.roomVersions.map(ServerRoomVersions.advertised) ?? .specDefault)
        case .confirmedAbsent: .known(.specDefault)
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }

    /// The version the server creates new rooms with, and so the one an upgrade proposes.
    package var defaultVersion: RoomVersion {
        switch self {
        case .advertised(let capability): RoomVersion(capability.defaultVersion)
        case .specDefault: RoomVersion.implied
        }
    }

    /// Whether the server labels `version` stable; anything not labelled `stable` is unstable.
    package func isStable(_ version: RoomVersion) -> Bool {
        switch self {
        case .advertised(let capability): capability.labelsStable(version.rawValue)
        case .specDefault: version == RoomVersion.implied
        }
    }

    /// Whether the server lists `version` as available, whatever its label: a version it can create.
    package func lists(_ version: RoomVersion) -> Bool {
        switch self {
        case .advertised(let capability): capability.lists(version.rawValue)
        case .specDefault: version == RoomVersion.implied
        }
    }

    /// Every listed version, in the byte order of its text.
    package var listed: [RoomVersion] {
        switch self {
        case .advertised(let capability): capability.listedVersions.compactMap { try? RoomVersionId($0) }.map(RoomVersion.init)
        case .specDefault: [RoomVersion.implied]
        }
    }
}

/// Whether the server labels a room's version stable.
package enum RoomVersionStanding: Sendable, Hashable {
    /// Labelled `stable`.
    case stable
    /// Not labelled `stable` (unlisted, `unstable`, or a label this build does not know).
    case unstable
}

/// What Fabric advises about one room's version (client-server `_index.md` "Room versions", the A31 repair R039): "Clients
/// should encourage users with sufficient permissions in a room to upgrade their room to the `default` version when the
/// room is using an `unstable` version."
///
/// ```swift
/// let advice = RoomVersionAdvice(current: version, versions: offered, tombstone: capabilities.sendState(tombstone, stateKey: ""))
/// if case .suggested(let target) = advice.suggestion { showUpgradeBanner(to: target) }
/// ```
package struct RoomVersionAdvice: Sendable, Equatable {
    /// The room's version (`m.room.create` `room_version`, version 1 when absent).
    package let current: RoomVersion
    /// How the server labels it.
    package let standing: RoomVersionStanding
    /// The server's default version, which an upgrade targets.
    package let target: RoomVersion
    /// Whether the user is encouraged to upgrade.
    package let suggestion: UpgradeSuggestion

    /// The advice for a room of version `current` on a server offering `versions`, the user's right to send the room's
    /// `m.room.tombstone` (the event an upgrade sends) being `tombstone`.
    package init(current: RoomVersion, versions: ServerRoomVersions, tombstone: CapabilityVerdict) {
        self.current = current
        standing = versions.isStable(current) ? .stable : .unstable
        target = versions.defaultVersion
        suggestion = Self.suggestion(standing: standing, current: current, target: target, tombstone: tombstone)
    }

    /// Whether the server's labels call for an upgrade: the room's version is unstable and the default is another
    /// version, whoever may perform it.
    package var isUpgradeRecommended: Bool {
        standing == .unstable && target != current
    }

    /// The suggestion: an unstable version, a different default, and the right to tombstone the room, in that order.
    private static func suggestion(standing: RoomVersionStanding, current: RoomVersion, target: RoomVersion, tombstone: CapabilityVerdict)
        -> UpgradeSuggestion
    {
        guard standing == .unstable else {
            return .withheld(.versionStable)
        }
        guard target != current else {
            return .withheld(.alreadyTheDefault)
        }
        switch tombstone {
        case .allowed: return .suggested(to: target)
        case .denied(let denial): return .withheld(.cannotUpgrade(denial))
        case .unknown(let missing): return .withheld(.permissionUnknown(missing))
        }
    }
}

/// Whether a room's members are encouraged to upgrade it.
package enum UpgradeSuggestion: Sendable, Equatable {
    /// Upgrade to this version, the server's default.
    case suggested(to: RoomVersion)
    /// No suggestion, for this first reason.
    case withheld(UpgradeWithheld)
}

/// Why no upgrade is suggested.
package enum UpgradeWithheld: Sendable, Equatable {
    /// The server labels the room's version stable.
    case versionStable
    /// The room already uses the server's default.
    case alreadyTheDefault
    /// The user may not send the room's tombstone.
    case cannotUpgrade(CapabilityDenial)
    /// The room's power levels or the user's membership are not known yet.
    case permissionUnknown(CapabilityUnknown)
}
