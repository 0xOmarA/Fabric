import FabricCore
import FabricNotify
import FabricPush
import FabricStore
import FabricTestTime
import Testing

/// `FinalSegmentRanker` ranks a final segment fed room by room exactly as PN 1.7.5 ranks the whole response at once:
/// the same individual grants in the same order, the same sound and the same budget, every other candidate summarised
/// exactly once, whatever order the rooms come in.
struct FinalSegmentRankerTests {
    /// Property over random responses (up to 40 rooms of up to 12 candidates, highlights, two-member rooms, ages that
    /// are young, older than a day or unknown, rooms with earlier grants, an episode with grants and a sound already
    /// spent or not): fed one room at a time in a shuffled order, the ranker grants what the whole-response rule
    /// grants, in its order, and summarises the rest.
    @Test(arguments: Array(UInt64(1)...UInt64(60)))
    func roomByRoomRankingEqualsWholeResponseRanking(seed: UInt64) throws {
        // Arrange
        var generator = SplitMix64(seed: seed)
        let response = try RandomResponse(generator: &generator)
        let expected = WholeResponseRule(policy: .standard, budget: response.budget).rank(response.candidates)

        // Act
        var ranker = FinalSegmentRanker(policy: .standard, budget: EpisodeBudget(used: response.budget.used, perRoom: [:], sound: response.budget.sound))
        var summarised: [CatchUpCandidate] = []
        for room in response.rooms.shuffled(using: &generator) {
            summarised += ranker.add(response.candidates.filter { $0.room == room }, roomGrants: response.budget.roomCount(room))
        }
        let ranking = ranker.finish()
        summarised += ranking.grants.filter { $0.presentation == .summarised }.map(\.candidate)
        let individual = ranking.grants.filter { $0.presentation == .individual }

        // Assert
        #expect(individual.map(\.candidate.subject) == expected.individual.map(\.candidate.subject))
        #expect(individual.map(\.sound) == expected.individual.map(\.sound))
        #expect(ranking.budget.used == expected.budget.used)
        #expect(ranking.budget.sound == expected.budget.sound)
        #expect(Set(summarised.map(\.subject)) == Set(expected.summarised.map(\.subject)))
        #expect(summarised.count == expected.summarised.count)
    }

    /// Property over the same random responses, fed one room at a time in a shuffled order, with the ranker's views
    /// metered in a census (`notify.rankerViews`): after every room, the ranker holds exactly each added room's best
    /// candidate and the candidates that may still take one of its open slots, 1 + min(slots left, young members)
    /// per room, so never more than the added rooms × (1 + 3) whatever a room holds; `add` returns every other member
    /// of the room at once, among them every member older than a day; and none is held once the ranker is gone.
    @Test(arguments: Array(UInt64(1)...UInt64(60)))
    func rankerHoldsEachRoomsBestAndOpenSlotsOnlyAfterEveryRoom(seed: UInt64) throws {
        // Arrange
        var generator = SplitMix64(seed: seed)
        let response = try RandomResponse(generator: &generator)
        let census = ResourceCensus.standalone()
        let views = census.heldBytes(CensusName("notify.rankerViews"))
        let policy = CatchUpPolicy.standard
        var violations: [String] = []
        var expectedHeld = 0
        var added = 0

        // Act
        do {
            var ranker = FinalSegmentRanker(
                policy: policy, budget: EpisodeBudget(used: response.budget.used, perRoom: [:], sound: response.budget.sound), census: census)
            for room in response.rooms.shuffled(using: &generator) {
                let members = response.candidates.filter { $0.room == room }
                let grants = response.budget.roomCount(room)
                let young = members.filter { Self.youngEnough($0.age, policy: policy) }.count
                let eligible = min(max(policy.individualPerRoom - grants, 0), young)
                let summarised = ranker.add(members, roomGrants: grants)
                expectedHeld += 1 + eligible
                added += 1
                if views.current != expectedHeld || views.current > added * (1 + policy.individualPerRoom) {
                    violations.append("room \(room): held \(views.current), expected \(expectedHeld)")
                }
                if summarised.count != members.count - eligible {
                    violations.append("room \(room): \(summarised.count) summarised of \(members.count) with \(eligible) eligible")
                }
                let old = Set(members.filter { !Self.youngEnough($0.age, policy: policy) }.map(\.subject))
                if !old.isSubset(of: Set(summarised.map(\.subject))) {
                    violations.append("room \(room): a member older than a day was kept")
                }
            }
            _ = ranker.finish()
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(5))")
        #expect(views.reading == HeldReading(current: 0, peak: expectedHeld, imbalances: 0))
    }

    /// Whether a candidate of `age` may take an individual slot (PN 1.7.5: at most a day old, or of unknown age).
    static func youngEnough(_ age: Knowledge<EventAge>, policy: CatchUpPolicy) -> Bool {
        guard case .known(let known) = age else {
            return true
        }
        return known.duration <= policy.individualMaxAge
    }
}

/// A random final segment's candidates and the episode budget before it.
private struct RandomResponse {
    /// The rooms, in room order.
    let rooms: [RoomNid]
    /// Every candidate.
    let candidates: [CatchUpCandidate]
    /// The budget before the ranking, with each room's earlier grants.
    let budget: EpisodeBudget

    /// A response drawn from `generator`.
    init(generator: inout SplitMix64) throws {
        let roomCount = Int.random(in: 1...40, using: &generator)
        var rooms: [RoomNid] = []
        var candidates: [CatchUpCandidate] = []
        var perRoom: [RoomNid: Int] = [:]
        var subject: Int64 = 1
        for index in 0..<roomCount {
            let room = try RoomNid(Int64(index + 1))
            rooms.append(room)
            perRoom[room] = Int.random(in: 0...4, using: &generator)
            let roomSize: RoomSize = Bool.random(using: &generator) ? .twoMembers : .other
            for _ in 0..<Int.random(in: 1...12, using: &generator) {
                let highlight: HighlightTweak = Int.random(in: 0..<5, using: &generator) == 0 ? .highlight : .plain
                let sound: SoundTweak = Bool.random(using: &generator) ? .standard : .none
                let age: Knowledge<EventAge>
                switch Int.random(in: 0..<6, using: &generator) {
                case 0: age = .unknown(.notReportedByServer)
                case 1: age = EventAge.atReceipt(reportedMilliseconds: Int64.random(in: 86_400_001...604_800_000, using: &generator), window: .unobserved)
                default: age = EventAge.atReceipt(reportedMilliseconds: Int64.random(in: 120_001...86_400_000, using: &generator), window: .unobserved)
                }
                let order = (0..<4).map { _ in UInt8.random(in: 0...255, using: &generator) }
                candidates.append(
                    CatchUpCandidate(room: room, subject: subject, order: order, highlight: highlight, sound: sound, roomSize: roomSize, age: age))
                subject += 1
            }
        }
        self.rooms = rooms
        self.candidates = candidates
        budget = EpisodeBudget(
            used: Int.random(in: 0...22, using: &generator), perRoom: perRoom, sound: Bool.random(using: &generator) ? .unused : .used)
    }
}

/// PN 1.7.5's final-segment rule over a whole response at once, written out as the design states it: rooms by their
/// best candidate (highlight, then two-member room, then the smallest known age, then the room), candidates in a
/// room by highlight then newest order; an individual slot while the room has fewer than 3, the episode fewer than
/// 20 and the age is at most a day or unknown; the one sound to the best sounding individual grant, highlights first,
/// while the episode's sound is unused.
private struct WholeResponseRule {
    /// The limits.
    let policy: CatchUpPolicy
    /// The budget before the ranking.
    let budget: EpisodeBudget

    /// The individual grants in order, the summarised candidates, and the budget after the ranking.
    func rank(_ candidates: [CatchUpCandidate]) -> RuleOutcome {
        var used = budget.used
        var perRoom: [RoomNid: Int] = [:]
        var individual: [CatchUpCandidate] = []
        var summarised: [CatchUpCandidate] = []
        let rooms = Dictionary(grouping: candidates, by: \.room).map { $0.value.sorted(by: Self.withinRoom) }.sorted { Self.acrossRooms($0[0], $1[0]) }
        for members in rooms {
            for candidate in members {
                let roomCount = budget.roomCount(candidate.room) + perRoom[candidate.room, default: 0]
                if roomCount < policy.individualPerRoom, used < policy.individualPerEpisode, Self.youngEnough(candidate.age, policy: policy) {
                    used += 1
                    perRoom[candidate.room, default: 0] += 1
                    individual.append(candidate)
                } else {
                    summarised.append(candidate)
                }
            }
        }
        var sounds = individual.map { _ in GrantSound.silent }
        var sound = budget.sound
        let sounding = individual.indices.filter { individual[$0].sound != .none }
        if sound == .unused, let best = sounding.first(where: { individual[$0].highlight == .highlight }) ?? sounding.first {
            sounds[best] = .sounds
            sound = .used
        }
        return RuleOutcome(
            individual: zip(individual, sounds).map { CatchUpGrantView(candidate: $0, sound: $1) }, summarised: summarised,
            budget: EpisodeBudget(used: used, perRoom: [:], sound: sound))
    }

    /// Highlights first, then newest order.
    private static func withinRoom(_ lhs: CatchUpCandidate, _ rhs: CatchUpCandidate) -> Bool {
        if lhs.highlight != rhs.highlight {
            return lhs.highlight == .highlight
        }
        return rhs.order.lexicographicallyPrecedes(lhs.order)
    }

    /// Rooms by their best candidate.
    private static func acrossRooms(_ lhs: CatchUpCandidate, _ rhs: CatchUpCandidate) -> Bool {
        if lhs.highlight != rhs.highlight {
            return lhs.highlight == .highlight
        }
        if lhs.roomSize != rhs.roomSize {
            return lhs.roomSize == .twoMembers
        }
        switch (lhs.age, rhs.age) {
        case (.known(let left), .known(let right)) where left != right: return left < right
        case (.known, .unknown), (.known, .confirmedAbsent), (.known, .unavailable): return true
        case (.unknown, .known), (.confirmedAbsent, .known), (.unavailable, .known): return false
        default: return lhs.room < rhs.room
        }
    }

    /// At most `individualMaxAge`, or unknown.
    private static func youngEnough(_ age: Knowledge<EventAge>, policy: CatchUpPolicy) -> Bool {
        guard case .known(let known) = age else {
            return true
        }
        return known.duration <= policy.individualMaxAge
    }
}

/// What the whole-response rule decided.
private struct RuleOutcome {
    /// The individual grants in order.
    let individual: [CatchUpGrantView]
    /// The summarised candidates.
    let summarised: [CatchUpCandidate]
    /// The budget after the ranking.
    let budget: EpisodeBudget
}

/// An individual grant as the rule decided it.
private struct CatchUpGrantView {
    /// The candidate.
    let candidate: CatchUpCandidate
    /// Whether it carries the episode's sound.
    let sound: GrantSound
}
