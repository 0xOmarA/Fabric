internal import Foundation

/// Which members a member stack shows (C28, kept from revision 2's composite): the two most recent speakers other than
/// the user, then the earliest joined members, never the user and never a third.
nonisolated package enum MemberStackMembers {
    /// Up to two members, in the order the stack draws them (top leading first).
    package static func pick<Member: Hashable>(recentSpeakers: [Member], joinedMembers: [Member], ownUser: Member) -> [Member] {
        var picked: [Member] = []
        for member in recentSpeakers + joinedMembers where member != ownUser && !picked.contains(member) {
            picked.append(member)
            if picked.count == 2 {
                break
            }
        }
        return picked
    }
}
