package import FabricCore
internal import FabricStore
internal import FabricSync

/// One voter a poll answer's faces show (DESIGN.md C44, as the replies bar's repliers): who, their name in the room and
/// their picture there.
nonisolated package struct PollVoter: Sendable, Hashable {
    /// The voter.
    package let user: UserId
    /// Their name in the room, when the member is named.
    package let name: UserText?
    /// Their picture in the room, which the face shows once decoded (C28).
    package let avatar: MxcUri?

    /// A voter from their parts.
    package init(user: UserId, name: UserText?, avatar: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.avatar = avatar
    }

    /// The most faces an answer shows.
    package static let shownLimit = 3
}

/// Names the voters a poll's answers show (DESIGN.md C44): for each answer, its first `PollVoter.shownLimit` voters in
/// the tally's order (the latest counted response first), as for a row's sender. It reads only the store, in
/// the snapshot of the row, so showing the faces asks the server for nothing.
extension RoomNames {
    /// The faces of each answer of `tally` in `room`, by answer ID; an answer without voters has none.
    nonisolated func voterFaces(of tally: PollTally, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [String: [PollVoter]]
    {
        var faces: [String: [PollVoter]] = [:]
        for answer in tally.answers where !answer.people.isEmpty {
            var shown: [PollVoter] = []
            for user in answer.people.prefix(PollVoter.shownLimit) {
                let name = try displayName(of: user, in: snapshot)
                shown.append(PollVoter(user: user, name: name, avatar: try avatar(of: user, snapshot: snapshot)))
            }
            faces[answer.answerID] = shown
        }
        return faces
    }
}
