package import FabricAPI
package import FabricCore
internal import FabricProtocol

/// Go to New Room's one gate (DESIGN [C60] "Go to New Room's gate", owner decision 15; the A32 extra): what the bar of
/// a tombstoned room offers, computed from facts the caller gathered, so every place that shows the answer shows the
/// same one. In order, first match wins:
///
/// - no valid successor: nothing anywhere;
/// - the user is joined to the successor: open it, nothing else checked;
/// - a full account whose server answered the successor's summary: the join conditions of [C60] on the summary's
///   `room_version`, `join_rule` and `allowed_room_ids` (the room-version row, then the join rule under the server's
///   advertised versions and the room version's feature matrix, `rooms/_index.md`);
/// - a guest: the successor's `m.room.guest_access` as a state read answered it;
/// - anything not known: offered, and a refused join takes the failure path.
///
/// ```swift
/// let offer = SuccessorGate.offer(for: links.successor, facts: facts)
/// ```
package enum SuccessorGate {
    /// The answer for `successor` (nil when the room has no valid tombstone) under `facts`.
    package static func offer(for successor: SuccessorLink?, facts: SuccessorFacts) -> SuccessorOffer {
        guard let successor else {
            return .none
        }
        if successor.isJoined {
            return .open(successor.room)
        }
        switch facts.access {
        case .guest:
            switch facts.guestAccess {
            case .refusesGuests: return .caption(.guestsNotAllowed)
            case .allowsGuests, .unknown: return .join(successor)
            }
        case .member:
            guard case .read(let summary) = facts.summary else {
                return .join(successor)
            }
            switch joinConditions(summary, facts: facts) {
            case .join: return .join(successor)
            case .askToJoin: return .askToJoin(successor)
            case .caption(let caption): return .caption(caption)
            }
        }
    }

    /// Checks the room’s version and then its join rule, shared by previews and room upgrades.
    package static func joinConditions(_ summary: RoomPreviewSummary, facts: SuccessorFacts) -> RoomJoinConditions {
        let version = summary.roomVersion.flatMap { try? RoomVersionId($0) }.map(RoomVersion.init)
        if let version, case .known(let offered) = facts.roomVersions, !offered.lists(version) {
            return .caption(.versionUnsupported(facts.server))
        }
        let advertised = facts.versions
        switch summary.joinRule {
        case nil, .public?:
            return .join
        case .restricted?:
            guard advertised.advertisesOrUnknown(atLeast: MatrixVersion(major: 1, minor: 2)), supports(.restrictedJoinRule, in: summary.roomVersion) else {
                return .caption(.needsInvitation)
            }
            return restricted(allowed: summary.allowedRooms, facts: facts)
        case .knock?:
            guard advertised.advertisesOrUnknown(atLeast: MatrixVersion(major: 1, minor: 1)), supports(.knocking, in: summary.roomVersion) else {
                return .caption(.needsInvitation)
            }
            return .askToJoin
        case .knockRestricted?:
            guard advertised.advertisesOrUnknown(atLeast: MatrixVersion(major: 1, minor: 3)), supports(.knockRestrictedJoinRule, in: summary.roomVersion)
            else {
                return .caption(.needsInvitation)
            }
            return summary.allowedRooms.contains(where: facts.joinedRooms.contains) ? .join : .askToJoin
        case .invite?, .private?, .unknown?:
            return .caption(.needsInvitation)
        }
    }

    /// A `restricted` successor: Join for a member of an allowed room, and Join while the list is not known (the
    /// summary's `allowed_room_ids` is optional and `RoomPreviewSummary` keeps no omitted list apart from an empty one,
    /// so an empty list is read as not known and the server decides); otherwise the first allowed room the store knows,
    /// or the needs-an-invitation caption when it knows none.
    private static func restricted(allowed: [RoomId], facts: SuccessorFacts) -> RoomJoinConditions {
        guard !allowed.isEmpty, !allowed.contains(where: facts.joinedRooms.contains) else {
            return .join
        }
        guard let named = allowed.first(where: facts.namedRooms.contains) else {
            return .caption(.needsInvitation)
        }
        return .caption(.restricted(onlyMembersOf: named))
    }

    /// Whether a room of version `text` applies `feature`: a version that could not be read at all is trusted; a
    /// version v1.19 does not define has none of the join features, whatever its name (DESIGN 3.15's version-features
    /// rule).
    private static func supports(_ feature: RoomVersionFeature, in text: String?) -> Bool {
        guard let text, let id = try? RoomVersionId(text) else {
            return true
        }
        guard case .known(let known) = RoomVersion(id) else {
            return false
        }
        return known.rules.features.contains(feature)
    }
}

/// The action a room's version and join rule allow.
package enum RoomJoinConditions: Sendable, Equatable {
    /// The room offers direct entry.
    case join
    /// The room allows a request to join.
    case askToJoin
    /// The account cannot currently enter and should see the reason.
    case caption(SuccessorCaption)
}

/// What Go to New Room's gate reads besides the tombstone.
package struct SuccessorFacts: Sendable, Equatable {
    /// The account's token access.
    package let access: TokenAccess
    /// The user's own server, which the room-version caption names.
    package let server: ServerName
    /// The versions the user's server advertises.
    package let versions: Knowledge<SupportedVersions>
    /// The room versions it offers.
    package let roomVersions: Knowledge<ServerRoomVersions>
    /// A full account's read of the successor's summary.
    package let summary: SuccessorSummary
    /// A guest's read of the successor's guest access.
    package let guestAccess: SuccessorGuestAccess
    /// The rooms the store shows the user joined to, among the successor's allowed rooms.
    package let joinedRooms: Set<RoomId>
    /// The rooms the store knows by name, among the successor's allowed rooms.
    package let namedRooms: Set<RoomId>

    /// Facts from their parts.
    package init(
        access: TokenAccess, server: ServerName, versions: Knowledge<SupportedVersions>, roomVersions: Knowledge<ServerRoomVersions>,
        summary: SuccessorSummary, guestAccess: SuccessorGuestAccess, joinedRooms: Set<RoomId>, namedRooms: Set<RoomId>
    ) {
        self.access = access
        self.server = server
        self.versions = versions
        self.roomVersions = roomVersions
        self.summary = summary
        self.guestAccess = guestAccess
        self.joinedRooms = joinedRooms
        self.namedRooms = namedRooms
    }
}

/// A full account's read of the successor's summary.
package enum SuccessorSummary: Sendable, Equatable {
    /// The server answered.
    case read(RoomPreviewSummary)
    /// Not read: a guest, a server outside the summary gate, or a read that failed.
    case notRead
}

/// A guest's read of the successor's `m.room.guest_access`.
package enum SuccessorGuestAccess: Sendable, Equatable {
    /// `can_join`.
    case allowsGuests
    /// Another value, answered with `200`.
    case refusesGuests
    /// Not read (a full account), or any error.
    case unknown
}

/// What the bar of a tombstoned room offers.
package enum SuccessorOffer: Sendable, Equatable {
    /// No valid successor: no action and no bar.
    case none
    /// The user is joined to the successor: Go to New Room selects it.
    case open(RoomId)
    /// Go to New Room joins the successor through the tombstone sender's server, then selects it.
    case join(SuccessorLink)
    /// Go to New Room opens the successor's preview with its bar at Ask to Join, sending nothing.
    case askToJoin(SuccessorLink)
    /// A caption and no button.
    case caption(SuccessorCaption)
}

/// Why the bar shows a caption in place of Go to New Room.
package enum SuccessorCaption: Sendable, Equatable {
    /// The user's server, named, does not offer the successor's room version.
    case versionUnsupported(ServerName)
    /// Only an invitation lets the user in.
    case needsInvitation
    /// Only members of this room, which the store knows by name, can join.
    case restricted(onlyMembersOf: RoomId)
    /// The successor does not allow guests.
    case guestsNotAllowed
}

/// The advertised-version gates of the join rules.
extension Knowledge<SupportedVersions> {
    /// Whether the server advertises `version` or later; versions not known yet are trusted, and a refusal takes the
    /// failure path.
    func advertisesOrUnknown(atLeast version: MatrixVersion) -> Bool {
        guard case .known(let known) = self else {
            return true
        }
        return known.advertises(atLeast: version)
    }
}
