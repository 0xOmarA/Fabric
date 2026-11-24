package import FabricCore
package import FabricStore
package import FabricSync
internal import os

/// Who voted for which answer of a poll and who has not, as Poll Details lists them (DESIGN.md C44, C66): each answer's
/// voters in the tally's order (the latest counted response first), each with their name and picture in the room, and the
/// joined members who have not voted while the room is small enough to list them.
///
/// It reads once, when asked: Poll Details reads when it opens and does not follow votes while it stays open, as the Seen
/// by list does not follow receipts.
///
/// ```swift
/// let reading = PollDetailsReading(room: room, account: me, readers: surface.readers)
/// if case .details(let details) = await reading.details(of: poll) { popover.show(details) }
/// ```
nonisolated package struct PollDetailsReading: Sendable {
    /// The room.
    let room: RoomId
    /// The account, whose queued vote counts as the card shows it.
    let account: UserId
    /// The store's readers.
    let readers: any SnapshotReading

    /// The most joined members a room may have for Poll Details to list who has not voted (DESIGN C44).
    package static let noVotesLimit = 50

    /// A reader of `room`'s polls for `account`, through `readers`.
    package init(room: RoomId, account: UserId, readers: any SnapshotReading) {
        self.room = room
        self.account = account
        self.readers = readers
    }

    /// The voters of the poll `poll` and who has not voted, read in one snapshot off the main actor; `.unknown` when the
    /// store holds no results for it.
    @concurrent package func details(of poll: EventId) async -> PollDetails {
        let room = room
        let account = account
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> PollDetails in
                let power = try RoomFacts(account: account).capabilities(of: room, in: snapshot).powerReading
                let fold = PollFold(ownUser: account, plaintext: DecryptedRelationPlaintext())
                guard case .tally(let tally) = try fold.tally(of: poll, in: snapshot, power: power) else {
                    return .unknown
                }
                var voters: [String: [PollDetailsPerson]] = [:]
                for answer in tally.answers {
                    var people: [PollDetailsPerson] = []
                    for user in answer.people {
                        people.append(try Self.person(user, in: room, snapshot: snapshot))
                    }
                    voters[answer.answerID] = people
                }
                var noVotes: [PollDetailsPerson]?
                if let absent = try PollFold.notVoted(in: tally, room: room, account: account, limit: Self.noVotesLimit, snapshot: snapshot) {
                    var people: [PollDetailsPerson] = []
                    for user in absent {
                        people.append(try Self.person(user, in: room, snapshot: snapshot))
                    }
                    noVotes = people
                }
                return .details(PollDetailsList(voters: voters, noVotes: noVotes))
            }.value
        } catch {
            Log.ui.error("the details of a poll could not be read: \(cases: error)")
            return .failed
        }
    }

    /// `user` with their name and picture in `room`.
    private static func person(_ user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PollDetailsPerson {
        PollDetailsPerson(
            user: user, name: try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot),
            avatar: try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot))
    }
}

/// What Poll Details lists.
nonisolated package enum PollDetails: Sendable, Equatable {
    /// The store currently holds no results for the poll.
    case unknown
    /// The store could not complete the read.
    case failed
    /// The voters and who has not voted.
    case details(PollDetailsList)
}

/// The people of a poll's Poll Details.
nonisolated package struct PollDetailsList: Sendable, Equatable {
    /// Each answer's voters, the latest counted response first, by answer ID.
    package let voters: [String: [PollDetailsPerson]]
    /// The joined members who have not voted, when the store holds the room's whole member list of at most
    /// `PollDetailsReading.noVotesLimit` joined members; nil otherwise, and the list leaves "No Votes" out.
    package let noVotes: [PollDetailsPerson]?

    /// A list from its parts.
    package init(voters: [String: [PollDetailsPerson]], noVotes: [PollDetailsPerson]?) {
        self.voters = voters
        self.noVotes = noVotes
    }
}

/// One person of Poll Details.
nonisolated package struct PollDetailsPerson: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their disambiguated name, when the summary projection names them.
    package let name: MemberNameLookup
    /// Their picture in the room, which their row shows once decoded (C28).
    package let avatar: MxcUri?

    /// A person with their name and picture.
    package init(user: UserId, name: MemberNameLookup, avatar: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.avatar = avatar
    }
}
