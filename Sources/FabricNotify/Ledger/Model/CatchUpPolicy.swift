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
    ///
    /// The ranking is made by a `FinalSegmentRanker` fed room by room, metering its views in `census`; the grants list
    /// the candidates it kept in rank order, then the ones it summarised as their rooms were added.
    package func rankFinalSegment(_ candidates: [CatchUpCandidate], budget: EpisodeBudget, census: ResourceCensus = .standalone()) -> CatchUpRanking {
        var ranker = FinalSegmentRanker(
            policy: self, budget: EpisodeBudget(used: budget.used, perRoom: [:], sound: budget.sound), census: census)
        var summarised: [CatchUpGrant] = []
        for (room, members) in Dictionary(grouping: candidates, by: \.room).sorted(by: { $0.key < $1.key }) {
            summarised += ranker.add(members, roomGrants: budget.roomCount(room)).map(CatchUpGrant.summarised)
        }
        let ranking = ranker.finish()
        return CatchUpRanking(grants: ranking.grants + summarised, budget: ranking.budget)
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
    fileprivate func isYoungEnoughForIndividual(_ age: Knowledge<EventAge>) -> Bool {
        guard case .known(let known) = age else {
            return true
        }
        return known.duration <= individualMaxAge
    }

    /// Marks the best sounding individual grant, when the episode's sound is unused and the grant qualifies.
    fileprivate static func withSound(_ grants: [CatchUpGrant], budget: EpisodeBudget, allowed: SoundEligibility) -> CatchUpRanking {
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
    fileprivate static func withinRoom(_ lhs: CatchUpCandidate, _ rhs: CatchUpCandidate) -> Bool {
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
    fileprivate static func acrossRooms(_ lhs: RankedRoom, _ rhs: RankedRoom) -> Bool {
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

    /// Notes the individual grants `room` had before this ranking (read when the room's candidates are ranked).
    fileprivate mutating func note(_ room: RoomNid, grants: Int) {
        perRoom[room] = grants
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

    /// A summarised grant of `candidate`.
    fileprivate static func summarised(_ candidate: CatchUpCandidate) -> CatchUpGrant {
        CatchUpGrant(candidate: candidate, presentation: .summarised, sound: .silent)
    }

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

/// The final segment's ranking of PN 1.7.5 (`CatchUpPolicy.rankFinalSegment`), fed one room at a time, holding only
/// what can still change: each room's best candidate, which places the room, and the candidates that may yet take an
/// individual slot.
///
/// A room can grant at most `individualPerRoom` less its earlier grants, and only to candidates young enough, taken
/// in the room's order; whether it grants them depends only on the rooms ranked before it, through the episode's
/// budget. So when a room is added, every other candidate of it is summarised whatever comes later, and `add`
/// returns those at once. A final segment that ranks a 30,000-candidate catch-up therefore holds a few views per
/// room, not a view and a grant per candidate grouped and sorted at once, which raised the agent's footprint by
/// about 12 MB in one transaction (BB 9.1, BB-A22).
///
/// ```swift
/// var ranker = FinalSegmentRanker(policy: .standard, budget: budget)
/// for room in rooms { summarise(ranker.add(room.candidates, roomGrants: room.earlierGrants)) }
/// let ranking = ranker.finish()   // the kept candidates' grants in rank order, and the budget
/// ```
///
/// The views it keeps (each room's best candidate and its eligible ones) count in the census's `notify.rankerViews`
/// (backbone 6.4, a count of views in a held-amount meter) until the ranker goes, so a test reads the peak against
/// rooms × (1 + `individualPerRoom`) with no footprint reading.
package struct FinalSegmentRanker: Sendable {
    /// The limits.
    private let policy: CatchUpPolicy
    /// The episode's budget, with the earlier grants of every room added so far.
    private var budget: EpisodeBudget
    /// The rooms added, each with what it keeps.
    private var rooms: [RankedRoom] = []
    /// The views `rooms` keep, in the census.
    private let views: HeldAmount
    /// The number of views `rooms` keep.
    private var viewCount = 0

    /// A ranking over an episode that has spent `budget` (its per-room counts come with each room), metering its views
    /// in `census`.
    package init(policy: CatchUpPolicy, budget: EpisodeBudget, census: ResourceCensus = .standalone()) {
        self.policy = policy
        self.budget = budget
        views = HeldAmount(in: census.heldBytes(CensusName("notify.rankerViews")))
    }

    /// Adds one room's candidates (all of them, in any order; `roomGrants` is the room's individual grants before
    /// this ranking) and returns the ones that are summarised whatever the other rooms hold.
    package mutating func add(_ members: [CatchUpCandidate], roomGrants: Int) -> [CatchUpCandidate] {
        let ordered = members.sorted(by: CatchUpPolicy.withinRoom)
        guard let best = ordered.first else {
            return []
        }
        budget.note(best.room, grants: roomGrants)
        let open = max(policy.individualPerRoom - roomGrants, 0)
        var eligible: [CatchUpCandidate] = []
        var summarised: [CatchUpCandidate] = []
        for candidate in ordered {
            if eligible.count < open, policy.isYoungEnoughForIndividual(candidate.age) {
                eligible.append(candidate)
            } else {
                summarised.append(candidate)
            }
        }
        rooms.append(RankedRoom(room: best.room, best: best, eligible: eligible))
        viewCount &+= 1 &+ eligible.count
        views.holds(viewCount)
        return summarised
    }

    /// The grants of the kept candidates in rank order (rooms by their best candidate, each room's in its order),
    /// individual while the episode has budget, with the episode's sound marked; and the budget after them.
    package func finish() -> CatchUpRanking {
        var budget = budget
        var grants: [CatchUpGrant] = []
        for room in rooms.sorted(by: CatchUpPolicy.acrossRooms) {
            for candidate in room.eligible {
                grants.append(budget.grant(candidate, individual: budget.used < policy.individualPerEpisode))
            }
        }
        return CatchUpPolicy.withSound(grants, budget: budget, allowed: .anyIndividual)
    }
}

/// One room of a final segment's ranking: its best candidate, which places it among the rooms, and the candidates
/// that may take one of its individual slots, best first.
private struct RankedRoom: Sendable {
    /// The room.
    let room: RoomNid
    /// The best candidate.
    let best: CatchUpCandidate
    /// The candidates young enough for an individual slot, as many as the room has slots open, best first.
    let eligible: [CatchUpCandidate]
}
