package import FabricCore
package import FabricPush
package import FabricStore

/// Limits for catch-up candidates (PN 1.7.5; fixed values, tested as properties).
///
/// An episode is the catch-up of one sync position. Its response's candidates are ranked once, in the segment
/// that advances the position, across every room; its gap-fill pages grant individual slots only to
/// highlights from the same budget; fetched placements outside any episode get a small per-transaction
/// allowance. Ranking is pure: the ledger hands it the candidates and the budget already used and writes what
/// it returns.
///
/// ```swift
/// let grants = CatchUpPolicy.standard.rankFinalSegment(candidates, budget: budget)
/// ```
package struct CatchUpPolicy: Sendable, Equatable {
    /// Individual notifications per room per episode, gap fill included (3).
    package let individualPerRoom: Int
    /// Individual notifications per episode across rooms, segments and gap-fill pages (20).
    package let individualPerEpisode: Int
    /// Clamped age above which a candidate is summarised only (24 h).
    package let individualMaxAge: Duration
    /// Clamped age above which a candidate is not notified, still unread (7 days).
    package let notifyMaxAge: Duration

    /// The values of PN 1.7.5.
    package static let standard = CatchUpPolicy(
        individualPerRoom: 3, individualPerEpisode: 20, individualMaxAge: .seconds(24 * 60 * 60), notifyMaxAge: .seconds(7 * 24 * 60 * 60))

    /// A policy from its values.
    package init(individualPerRoom: Int, individualPerEpisode: Int, individualMaxAge: Duration, notifyMaxAge: Duration) {
        self.individualPerRoom = individualPerRoom
        self.individualPerEpisode = individualPerEpisode
        self.individualMaxAge = individualMaxAge
        self.notifyMaxAge = notifyMaxAge
    }

    /// Whether a known clamped age is above `notifyMaxAge` (an unknown age is never too old).
    package func isTooOld(_ age: Knowledge<EventAge>) -> Bool {
        guard case .known(let known) = age else {
            return false
        }
        return known.duration > notifyMaxAge
    }

    /// The final segment's ranking (PN 1.7.5 "Final segment"): rooms by their best candidate (highlight, then
    /// two-member rooms, then newest), candidates in a room by highlight then newest stream order; an
    /// individual slot while the room has fewer than `individualPerRoom` in the episode, the age is at most
    /// `individualMaxAge` or unknown, and the episode has granted fewer than `individualPerEpisode`; every
    /// other candidate is summarised. The one catch-up sound goes to the best individual grant that has a
    /// sound (highlight first) when the episode's sound is unused.
    package func rankFinalSegment(_ candidates: [CatchUpCandidate], budget: EpisodeBudget) -> CatchUpRanking {
        var budget = budget
        var grants: [CatchUpGrant] = []
        let rooms = Dictionary(grouping: candidates, by: \.room).compactMap { room, members in
            RankedRoom(room: room, members: members.sorted(by: Self.withinRoom))
        }.sorted(by: Self.acrossRooms)
        for room in rooms {
            for candidate in room.members {
                let individual =
                    budget.roomCount(candidate.room) < individualPerRoom && budget.used < individualPerEpisode
                    && isYoungEnoughForIndividual(candidate.age)
                grants.append(budget.grant(candidate, individual: individual))
            }
        }
        return Self.withSound(grants, budget: budget, allowed: .anyIndividual)
    }

    /// A gap-fill page of an episode (PN 1.7.5): individual slots only for highlights, within the same per-room
    /// and per-episode limits; every other candidate joins its room's summary. The episode's sound may go only
    /// to a highlight.
    package func rankGapPage(_ candidates: [CatchUpCandidate], budget: EpisodeBudget) -> CatchUpRanking {
        var budget = budget
        let grants = candidates.sorted(by: Self.withinRoom).map { candidate in
            let individual =
                candidate.highlight == .highlight && budget.roomCount(candidate.room) < individualPerRoom
                && budget.used < individualPerEpisode && isYoungEnoughForIndividual(candidate.age)
            return budget.grant(candidate, individual: individual)
        }
        return Self.withSound(grants, budget: budget, allowed: .highlightsOnly)
    }

    /// Fetched placements outside any episode (a visible-gap page, a bootstrap chunk, an island merge, a gap
    /// fill created outside an episode): per transaction, individual slots only for highlights and two-member
    /// rooms, at most `individualPerRoom` per room; everything else summarised; never a sound.
    package func rankFetched(_ candidates: [CatchUpCandidate]) -> CatchUpRanking {
        var budget = EpisodeBudget(used: 0, perRoom: [:], sound: .used)
        let grants = candidates.sorted(by: Self.withinRoom).map { candidate in
            let eligible = candidate.highlight == .highlight || candidate.roomSize == .twoMembers
            let individual = eligible && budget.roomCount(candidate.room) < individualPerRoom && isYoungEnoughForIndividual(candidate.age)
            return budget.grant(candidate, individual: individual)
        }
        return CatchUpRanking(grants: grants, budget: budget)
    }

    /// Whether the age allows an individual slot: at most `individualMaxAge`, or unknown.
    private func isYoungEnoughForIndividual(_ age: Knowledge<EventAge>) -> Bool {
        guard case .known(let known) = age else {
            return true
        }
        return known.duration <= individualMaxAge
    }

    /// Marks the best sounding individual grant, when the episode's sound is unused and the grant qualifies.
    private static func withSound(_ grants: [CatchUpGrant], budget: EpisodeBudget, allowed: SoundEligibility) -> CatchUpRanking {
        var budget = budget
        guard budget.sound == .unused else {
            return CatchUpRanking(grants: grants, budget: budget)
        }
        let eligible = grants.indices.filter { index in
            let grant = grants[index]
            guard grant.presentation == .individual, grant.candidate.sound != .none else {
                return false
            }
            switch allowed {
            case .anyIndividual: return true
            case .highlightsOnly: return grant.candidate.highlight == .highlight
            }
        }
        let best = eligible.min { lhs, rhs in
            let left = grants[lhs].candidate
            let right = grants[rhs].candidate
            if left.highlight != right.highlight {
                return left.highlight == .highlight
            }
            return lhs < rhs
        }
        guard let best else {
            return CatchUpRanking(grants: grants, budget: budget)
        }
        var sounded = grants
        sounded[best] = grants[best].sounding()
        budget.sound = .used
        return CatchUpRanking(grants: sounded, budget: budget)
    }

    /// Candidates of one room: highlights first, then newest stream order.
    private static func withinRoom(_ lhs: CatchUpCandidate, _ rhs: CatchUpCandidate) -> Bool {
        if lhs.highlight != rhs.highlight {
            return lhs.highlight == .highlight
        }
        if lhs.room != rhs.room {
            return lhs.room < rhs.room
        }
        return rhs.order.lexicographicallyPrecedes(lhs.order)
    }

    /// Rooms by their best candidate: a highlight, then a two-member room, then the newest (the smallest known
    /// clamped age; an unknown age ranks after known ones), then the room integer for a total order.
    private static func acrossRooms(_ lhs: RankedRoom, _ rhs: RankedRoom) -> Bool {
        let left = lhs.best
        let right = rhs.best
        if left.highlight != right.highlight {
            return left.highlight == .highlight
        }
        if left.roomSize != right.roomSize {
            return left.roomSize == .twoMembers
        }
        switch (left.age, right.age) {
        case (.known(let leftAge), .known(let rightAge)) where leftAge != rightAge:
            return leftAge < rightAge
        case (.known, .unknown), (.known, .confirmedAbsent), (.known, .unavailable):
            return true
        case (.unknown, .known), (.confirmedAbsent, .known), (.unavailable, .known):
            return false
        default:
            return lhs.room < rhs.room
        }
    }
}

/// One catch-up candidate as the policy ranks it.
package struct CatchUpCandidate: Sendable, Equatable {
    /// The room.
    package let room: RoomNid
    /// The subject (event nid value), which identifies the candidate.
    package let subject: Int64
    /// The main-sequence key, compared within the room only.
    package let order: [UInt8]
    /// Whether the decision highlights.
    package let highlight: HighlightTweak
    /// The decision's sound tweak.
    package let sound: SoundTweak
    /// Whether the room is a two-member room.
    package let roomSize: RoomSize
    /// The clamped age at receipt.
    package let age: Knowledge<EventAge>

    /// A candidate from its parts.
    package init(
        room: RoomNid, subject: Int64, order: [UInt8], highlight: HighlightTweak, sound: SoundTweak, roomSize: RoomSize, age: Knowledge<EventAge>
    ) {
        self.room = room
        self.subject = subject
        self.order = order
        self.highlight = highlight
        self.sound = sound
        self.roomSize = roomSize
        self.age = age
    }
}

/// Whether a room counts as a two-member room for ranking (`m.joined_member_count` of 2).
package enum RoomSize: Sendable, Equatable {
    /// Exactly two joined members.
    case twoMembers
    /// Any other count, or unknown.
    case other
}

/// The budget an episode has spent: individual grants overall and per room, and its one sound.
package struct EpisodeBudget: Sendable, Equatable {
    /// Individual grants of the episode so far.
    package private(set) var used: Int
    /// Individual grants per room so far.
    package private(set) var perRoom: [RoomNid: Int]
    /// Whether the episode's sound is spent.
    package fileprivate(set) var sound: EpisodeSound

    /// A budget from its parts.
    package init(used: Int, perRoom: [RoomNid: Int], sound: EpisodeSound) {
        self.used = used
        self.perRoom = perRoom
        self.sound = sound
    }

    /// Individual grants of `room` so far.
    package func roomCount(_ room: RoomNid) -> Int {
        perRoom[room] ?? 0
    }

    /// Records one decision and returns its grant.
    fileprivate mutating func grant(_ candidate: CatchUpCandidate, individual: Bool) -> CatchUpGrant {
        guard individual else {
            return CatchUpGrant(candidate: candidate, presentation: .summarised, sound: .silent)
        }
        used += 1
        perRoom[candidate.room, default: 0] += 1
        return CatchUpGrant(candidate: candidate, presentation: .individual, sound: .silent)
    }
}

/// What the policy decided for one candidate.
package struct CatchUpGrant: Sendable, Equatable {
    /// The candidate.
    package let candidate: CatchUpCandidate
    /// Individual or summarised.
    package let presentation: Presentation
    /// Whether this present carries the episode's sound.
    package let sound: GrantSound

    /// The same grant carrying the episode's sound.
    fileprivate func sounding() -> CatchUpGrant {
        CatchUpGrant(candidate: candidate, presentation: presentation, sound: .sounds)
    }
}

/// Whether a grant sounds.
package enum GrantSound: Sendable, Equatable {
    /// With the decision's sound.
    case sounds
    /// Silent.
    case silent
}

/// The grants of one ranking and the budget after them.
package struct CatchUpRanking: Sendable, Equatable {
    /// One grant per candidate.
    package let grants: [CatchUpGrant]
    /// The budget after the grants.
    package let budget: EpisodeBudget
}

/// Which grants may take the episode's sound.
private enum SoundEligibility {
    /// Any individual grant with a sound (the final segment).
    case anyIndividual
    /// Only highlights (gap-fill pages).
    case highlightsOnly
}

/// One room's candidates in rank order.
private struct RankedRoom {
    /// The room.
    let room: RoomNid
    /// Its candidates, best first.
    let members: [CatchUpCandidate]
    /// The best candidate.
    let best: CatchUpCandidate

    /// A ranked room; nil without members, which grouping never produces.
    init?(room: RoomNid, members: [CatchUpCandidate]) {
        guard let best = members.first else {
            return nil
        }
        self.room = room
        self.members = members
        self.best = best
    }
}
