/// The account's membership and, for an invitation, who sent it.
package enum OwnMembershipFact: Sendable, Equatable {
    case joined
    /// Invited, by the inviter the stripped state named.
    case invited(inviter: InviterFact)
    case knocked
    /// Left, kicked or rejected.
    case left
    case banned
    /// Never joined: a public room read without joining because anyone may read its history.
    case outsider
}

/// Who sent an invite.
package enum InviterFact: Sendable, Equatable {
    /// The sender of the own invite member event in the stripped state.
    case named(UserId)
    /// The stripped state did not name one.
    case notNamed
}
