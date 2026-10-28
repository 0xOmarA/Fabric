package import FabricCore
package import FabricProtocol

/// What a room's join rule lets a user who holds no membership that decides it do to get in (`_index.md` "Room
/// membership", "Knocking on rooms", "Restricted rooms"; DESIGN 3.16 "Join rule per row"): the one rule the public
/// rooms directory and the room preview both read, so a room never offers one thing in its directory row and another
/// in its preview.
///
/// The spec keeps the directory's visibility apart from the join rule: "Rooms with a join rule of `knock`, for
/// instance, could reasonably be published in the directory, too" (`_index.md` "Room directory"), so a listed room is
/// not a room anyone can join. An absent rule is `public`, as `public_rooms_chunk.yaml` and `room_summary.yaml` say.
///
/// ```swift
/// switch DirectoryJoinAction(joinRule: room.joinRule, allowedRooms: []) {
/// case .knock: askToJoin(room)
/// case .needsInvitation: explainInvitation(room)
/// default: join(room)
/// }
/// ```
nonisolated package enum DirectoryJoinAction: Sendable, Hashable {
    /// Join it at once (`public`, or no rule).
    case join
    /// Join it through the room's restriction (`restricted`): the server lets the user in when they are joined to one
    /// of the allowed rooms, which only the server can tell for sure.
    case joinRestricted(allowedRooms: [RoomId])
    /// Either join through the restriction or ask to join (`knock_restricted`): "This room can be joined as though it
    /// was `restricted` *or* `knock`" (`_index.md` "Join rules"). A join without an invite applies the `restricted`
    /// rule; a knock applies the `knock` rule, which lets anyone ask.
    case joinRestrictedOrKnock(allowedRooms: [RoomId])
    /// Ask to join (`knock`): `POST /knock/{roomIdOrAlias}`, which the room's members answer.
    case knock
    /// Only an invitation lets the user in (`invite`, `private`, or a rule Fabric does not know), so nothing is sent.
    case needsInvitation

    /// The action the join rule `joinRule` gives, `allowedRooms` naming the rooms whose members a restricted rule
    /// lets in (empty when the source does not state them, as a directory entry never does).
    package init(joinRule: JoinRule?, allowedRooms: [RoomId]) {
        switch joinRule {
        case nil, .public?: self = .join
        case .restricted?: self = .joinRestricted(allowedRooms: allowedRooms)
        case .knockRestricted?: self = .joinRestrictedOrKnock(allowedRooms: allowedRooms)
        case .knock?: self = .knock
        case .invite?, .private?, .unknown?: self = .needsInvitation
        }
    }
}
