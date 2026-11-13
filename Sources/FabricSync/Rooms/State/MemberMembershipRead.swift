package import FabricCore
package import FabricStore

/// One person's membership in one room as the store holds it: what a person's menu reads to offer Remove and Ban to a
/// member and Unban to a banned person (DC 12.1).
///
/// ```swift
/// let membership = try MemberMembershipRead.membership(of: bob, in: room, snapshot: snapshot)
/// ```
package enum MemberMembershipRead {
    /// The membership of `user` in `room`; nil when the store holds no member event of them there.
    package static func membership(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Membership? {
        guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let member) = try snapshot.lookup(user) else {
            return nil
        }
        return try snapshot.query(MemberMembershipQuery.ofMember, Parameters(nid, member)).first?.membership
    }
}
