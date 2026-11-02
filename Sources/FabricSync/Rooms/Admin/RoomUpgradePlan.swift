package import FabricAPI
package import FabricCore
package import FabricProtocol
package import FabricStore

/// The headless plan of one room's upgrade (`POST /rooms/{roomId}/upgrade`, `room_upgrades.yaml`; the A31 repairs
/// R039 and R057): the room's version and how the server labels it, the server's default and available versions, the
/// room's creators and the user's right to send the tombstone the upgrade writes.
///
/// It proposes the server's default version (client-server `_index.md` "Room versions"), carries the room's other
/// creators to a target that has `additional_creators` (`room_upgrades.yaml`: "If the room being upgraded has additional
/// creators, they are *not* automatically copied to the new room. The full set of additional creators needs to be set
/// to retain (or add/remove) more room creators"), and refuses, before anything is queued, a target the server does not
/// list, a target equal to or older than the room's version, and a user whose power is below the tombstone's level.
///
/// ```swift
/// guard case .plan(let plan) = try RoomUpgradePlan.read(room, account: me, capabilities: facts.capabilities, in: snapshot) else { return }
/// let command = try plan.command(to: .serverDefault, creators: .carried)
/// ```
package struct RoomUpgradePlan: Sendable, Equatable {
    /// The room to upgrade.
    package let room: RoomId
    /// The account that upgrades it, which becomes the new room's creator.
    package let upgrader: UserId
    /// The advice on the room's version.
    package let advice: RoomVersionAdvice
    /// The versions the server offers.
    package let versions: ServerRoomVersions
    /// The room's creators, when its create event reads.
    package let creators: Knowledge<RoomCreators>
    /// The user's right to send the room's `m.room.tombstone`.
    package let tombstone: CapabilityVerdict

    /// A plan from its parts.
    package init(
        room: RoomId, upgrader: UserId, advice: RoomVersionAdvice, versions: ServerRoomVersions, creators: Knowledge<RoomCreators>,
        tombstone: CapabilityVerdict
    ) {
        self.room = room
        self.upgrader = upgrader
        self.advice = advice
        self.versions = versions
        self.creators = creators
        self.tombstone = tombstone
    }

    /// The plan of `room` for `account`, from the store and the server's stored capabilities; unknown while the server's
    /// versions or the room's version are not known.
    package static func read(_ room: RoomId, account: UserId, capabilities: Knowledge<ServerCapabilities>, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> RoomUpgradePlanReading
    {
        let offered: ServerRoomVersions
        switch ServerRoomVersions.from(capabilities) {
        case .known(let known): offered = known
        case .confirmedAbsent, .unknown, .unavailable: return .unknown(.serverVersions)
        }
        let facts = RoomFacts(account: account)
        let current: RoomVersion
        switch try facts.roomVersion(of: room, in: snapshot) {
        case .known(let version): current = version
        case .confirmedAbsent, .unknown, .unavailable: return .unknown(.roomVersion)
        }
        let capabilities = try facts.capabilities(of: room, in: snapshot)
        let creators: Knowledge<RoomCreators> =
            switch capabilities.powerReading {
            case .known(let power): .known(power.creators)
            case .unknown(let reason): .unknown(reason)
            }
        let tombstone = (try? EventType("m.room.tombstone")).map { capabilities.sendState($0, stateKey: "") } ?? .unknown(.power(.partialData))
        let advice = RoomVersionAdvice(current: current, versions: offered, tombstone: tombstone)
        return .plan(RoomUpgradePlan(room: room, upgrader: account, advice: advice, versions: offered, creators: creators, tombstone: tombstone))
    }

    /// The version the plan proposes: the server's default.
    package var proposedTarget: RoomVersion {
        advice.target
    }

    /// The creators carried to a room of version `target` unless the caller changes them: the room's creators other
    /// than the upgrader, when the room's version has `additional_creators` (version 12 on) and `target` may have them.
    /// An older room's create sender holds an ordinary power level, so making them a creator of the new room would raise
    /// them above every level; a known target without the feature would ignore the field, so nothing is sent to it.
    package func carriedCreators(to target: RoomVersion) -> [UserId] {
        guard Self.mayHaveAdditionalCreators(target), Self.hasAdditionalCreators(advice.current), case .known(let known) = creators else {
            return []
        }
        return known.users.filter { $0 != upgrader }
    }

    /// The upgrade command to `target` with `choice`'s additional creators, or why it is refused before anything is
    /// queued: a version the server does not list, one that is not newer than the room's (the same text, or a known
    /// version below the room's known version; unknown versions are opaque and only compared for equality), or a user
    /// below the tombstone's level. A right to tombstone that is not known yet leaves the answer to the server.
    package func command(to target: UpgradeTarget, creators choice: UpgradeCreators) throws(UpgradeRefusal) -> RoomAdminCommand {
        let version: RoomVersion =
            switch target {
            case .serverDefault: advice.target
            case .version(let chosen): chosen
            }
        guard versions.lists(version) else {
            throw .versionNotOffered(version)
        }
        if version == advice.current {
            throw .notNewer(current: advice.current, target: version)
        }
        if case .known(let currentKnown) = advice.current, case .known(let targetKnown) = version, targetKnown < currentKnown {
            throw .notNewer(current: advice.current, target: version)
        }
        if case .denied(let denial) = tombstone {
            throw .cannotUpgrade(denial)
        }
        let additional: [UserId] =
            switch choice {
            case .carried: carriedCreators(to: version)
            case .chosen(let chosen): Self.mayHaveAdditionalCreators(version) ? Self.unique(chosen.filter { $0 != upgrader }) : []
            }
        return RoomAdminCommand(.upgradeRoom(room, version: version.rawValue, additionalCreators: additional))
    }

    /// Whether rooms of `version` have `additional_creators`: a known version from 12 on.
    private static func hasAdditionalCreators(_ version: RoomVersion) -> Bool {
        guard case .known(let known) = version else {
            return false
        }
        return known.rules.features.contains(.additionalCreators)
    }

    /// Whether an upgrade to `version` should carry `additional_creators`: a known version that has them, or a version
    /// this build does not know, since `room_upgrades.yaml` has a server ignore the field "when upgrading to a room
    /// version which doesn't support additional creators", so sending it loses nothing and keeps the creators where the
    /// newer version has them.
    private static func mayHaveAdditionalCreators(_ version: RoomVersion) -> Bool {
        guard case .known = version else {
            return true
        }
        return hasAdditionalCreators(version)
    }

    /// `users` without repetitions, first occurrence kept.
    private static func unique(_ users: [UserId]) -> [UserId] {
        var seen: Set<UserId> = []
        return users.filter { seen.insert($0).inserted }
    }
}

/// What reading a room's upgrade plan found.
package enum RoomUpgradePlanReading: Sendable, Equatable {
    /// The plan.
    case plan(RoomUpgradePlan)
    /// A fact the plan needs is not known yet.
    case unknown(UpgradePlanGap)
}

/// The fact an upgrade plan lacks.
package enum UpgradePlanGap: Sendable, Equatable {
    /// The server's capabilities were never read, or the read failed.
    case serverVersions
    /// The room's `m.room.create` has not arrived, or names no readable version.
    case roomVersion
}

/// The version an upgrade targets.
package enum UpgradeTarget: Sendable, Equatable {
    /// The server's default, the version the plan proposes.
    case serverDefault
    /// A version the user chose.
    case version(RoomVersion)
}

/// The additional creators an upgrade sends.
package enum UpgradeCreators: Sendable, Equatable {
    /// The room's creators other than the upgrader, where both versions have them (`carriedCreators(to:)`).
    case carried
    /// The users the caller chose after adding or removing creators; the upgrader is left out, being the new room's
    /// creator already, and a known target without `additional_creators` sends none.
    case chosen([UserId])
}

/// Why an upgrade is refused before it is queued.
package enum UpgradeRefusal: Error, Sendable, Equatable {
    /// The server does not list the version among its available versions.
    case versionNotOffered(RoomVersion)
    /// The target is the room's own version or an older one.
    case notNewer(current: RoomVersion, target: RoomVersion)
    /// The user may not send the room's tombstone.
    case cannotUpgrade(CapabilityDenial)
}
