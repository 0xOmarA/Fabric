/// The code requirement one side of the program connection places on the other (agent access 3.2, 3.4; AA-P2): the
/// other side's signing identifier under Apple's anchor, signed by this side's own team, read from this process's own
/// signature. A build signed with no team (an ad-hoc test build) can require only the identifier. A signature that
/// could not be read is neither: it proves nothing about this build, so the requirement is one no code meets and no
/// connection is made, rather than an identifier-only requirement any same-user ad-hoc program named like the helper
/// would meet.
///
/// ```swift
/// let text = SigningRequirement.text(identifier: "app.fabric.mac.mcp", ownTeam: .team("ABCDE12345"))
/// ```
package enum SigningRequirement {
    /// The requirement language's constant that no code satisfies.
    package static let unsatisfiable = "never"

    /// The requirement on code signed as `identifier`, for a process whose own team is `ownTeam`.
    package static func text(identifier: String, ownTeam: OwnTeamReading) -> String {
        switch ownTeam {
        case .team(let team):
            "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        case .noTeam:
            "identifier \"\(identifier)\""
        case .unreadable:
            unsatisfiable
        }
    }
}

/// What this process's own signature says of its team.
package enum OwnTeamReading: Sendable, Equatable {
    /// Signed by this team.
    case team(String)
    /// The signature was read and names no team (ad-hoc).
    case noTeam
    /// The signature could not be read (the bundle on disk changed under the running process, a Security error).
    case unreadable
}
