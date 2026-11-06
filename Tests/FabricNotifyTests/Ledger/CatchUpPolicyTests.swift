import FabricCore
import FabricNotify
import FabricPush
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN-T6: the catch-up policy respects the episode's caps, ages and sound across segments, yields, re-requests and
/// gap-fill pages (PN 1.7.5; R2-NOTIFICATIONS-03, R2-INTEGRITY-07, R3-NOTIFICATIONS-07, R3-INTEGRITY-07).
@Suite(.scratchDirectory)
struct CatchUpPolicyTests {
    /// A sender in every room.
    static let alice = try! UserId("@alice:example.org")
    /// A third member of group rooms.
    static let bob = try! UserId("@bob:example.org")
    /// Seven days in milliseconds.
    static let week: Int64 = 7 * 24 * 60 * 60 * 1_000

    /// Property over random episodes: a response split into random segments, a yield and re-request from the same
    /// `since`, then random gap-fill pages: at most 3 individual notifications per room and 20 per episode, gap-fill
    /// individuals only for highlights, nothing older than 7 days, at most one catch-up sound and none when a live
    /// present of the response sounded, every candidate individual, summarised or too old exactly once, the final
    /// ranking equal to ranking the whole response at once, and no episode row once its gap work ended.
    @Test(arguments: Array(UInt64(1)...UInt64(40)))
    func catchUpPolicyRespectsEpisodeCapsAgesAndSound(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let fixture = try await LedgerFixture.make()
        let scenario = EpisodeScenario(seed: seed, generator: &generator)
        try await fixture.createRooms(scenario.rooms.map { RoomMembers(room: $0.id, members: $0.direct ? [Self.alice] : [Self.alice, Self.bob]) })

        // Act
        try await scenario.apply(to: fixture, generator: &generator)
        let afterResponse = try await LedgerSnapshot.read(fixture, scenario: scenario)
        try await scenario.fillGaps(fixture, generator: &generator)
        let final = try await LedgerSnapshot.read(fixture, scenario: scenario)
        let expected = try await scenario.wholeResponseRanking(fixture, liveSounded: afterResponse.liveSounded)

        // Assert
        #expect(final.individualByRoom.values.allSatisfy { $0 <= 3 }, "per room \(final.individualByRoom)")
        #expect(final.individualTotal <= 20)
        #expect(final.gapIndividualsNotHighlight == 0)
        #expect(final.notifiedTooOld == 0)
        #expect(final.catchUpSounds <= 1)
        if afterResponse.liveSounded {
            #expect(final.catchUpSounds == 0)
        }
        #expect(final.pending == 0)
        #expect(final.undecided == 0)
        #expect(afterResponse.responseIndividuals == expected)
        #expect(final.episodes == 0)
        await fixture.release()
    }

    /// PN-S55: a catch-up cut by an owner change after any segment but the last (the next owner, with fresh memory,
    /// takes over the store the first one left and re-requests the response from the same `since`) is still one
    /// episode: at most 3 individual notifications per room and 20 overall, gap-fill individuals only for highlights,
    /// nothing older than 7 days, at most one catch-up sound and none when a live present of the response sounded,
    /// every candidate decided exactly once, the final ranking equal to ranking the whole response at once, and no
    /// episode row once its gap work ended. The old system test cut the catch-up by quitting or killing a host while a
    /// throttled body flowed, so where it landed was throughput against a poll.
    @Test(arguments: Array(UInt64(1)...UInt64(40)))
    func catchUpCutByAnOwnerChangeAfterAnySegmentStaysOneEpisode(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let first = try await LedgerFixture.make()
        let scenario = EpisodeScenario(seed: seed, generator: &generator, minimumSegments: 2)
        try await first.createRooms(scenario.rooms.map { RoomMembers(room: $0.id, members: $0.direct ? [Self.alice] : [Self.alice, Self.bob]) })

        // Act
        let owner = try await scenario.applyAcrossAnOwnerChange(from: first)
        let afterResponse = try await LedgerSnapshot.read(owner, scenario: scenario)
        try await scenario.fillGaps(owner, generator: &generator)
        let final = try await LedgerSnapshot.read(owner, scenario: scenario)
        let expected = try await scenario.wholeResponseRanking(owner, liveSounded: afterResponse.liveSounded)

        // Assert
        #expect(afterResponse.episodes <= 1)
        #expect(final.individualByRoom.values.allSatisfy { $0 <= 3 }, "per room \(final.individualByRoom)")
        #expect(final.individualTotal <= 20)
        #expect(final.gapIndividualsNotHighlight == 0)
        #expect(final.notifiedTooOld == 0)
        #expect(final.catchUpSounds <= 1)
        if afterResponse.liveSounded {
            #expect(final.catchUpSounds == 0)
        }
        #expect(final.pending == 0)
        #expect(final.undecided == 0)
        #expect(afterResponse.responseIndividuals == expected)
        #expect(final.episodes == 0)
        await owner.release()
    }

    /// Two since-less responses (skeletons after a continuity loss) of different continuity epochs open two episodes
    /// with fresh budgets and sounds, while a re-request in one epoch continues its episode.
    @Test func continuityEpochsOpenFreshEpisodes() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let rooms = (0..<4).map { try! RoomId("!dm\($0):example.org") }
        for room in rooms {
            try await fixture.createRoom(room, members: [Self.alice])
        }
        let hour: Int64 = 60 * 60 * 1_000
        var firstEpisodes: [LedgerEpisode] = []
        var secondEpisodes: [LedgerEpisode] = []

        // Act
        for (index, room) in rooms.prefix(4).enumerated() {
            let events = (0..<5).map { TestEvent.text("$e1_\(index)_\($0)", from: Self.alice, "m", age: hour) }
            let segment: BatchSegment = index == 3 ? .final(index: index) : .partial(index: index)
            if index == 3 {
                firstEpisodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }
            }
            try await fixture.syncMany([RoomTimeline(room: room, events: events, limited: false)], origin: LedgerOrigins.continuitySkeleton(epoch: 2, segment))
        }
        for (index, room) in rooms.prefix(4).enumerated() {
            let events = (0..<5).map { TestEvent.text("$e2_\(index)_\($0)", from: Self.alice, "m", age: hour) }
            let segment: BatchSegment = index == 3 ? .final(index: index) : .partial(index: index)
            if index == 3 {
                secondEpisodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }
            }
            try await fixture.syncMany([RoomTimeline(room: room, events: events, limited: false)], origin: LedgerOrigins.continuitySkeleton(epoch: 3, segment))
        }
        let presented = try await fixture.presented()
        let individual = presented.filter { $0.request?.category == .message }
        let sounding = individual.filter { $0.request?.sound != NotificationSound.none }

        // Assert
        #expect(firstEpisodes.count == 1)
        #expect(secondEpisodes.count == 1)
        #expect(firstEpisodes.first?.digest != secondEpisodes.first?.digest)
        #expect(firstEpisodes.first?.id != secondEpisodes.first?.id)
        #expect(individual.count == 24)
        #expect(sounding.count == 2)
        await fixture.release()
    }

    /// Gap work whose gap DC marks `unavailable` (a definitive rejection, no progress, a deterministic merge fault) is
    /// deleted in that transaction and its episode ends.
    @Test func unavailableGapEndsItsWorkAndItsEpisode() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let room = try RoomId("!limited:example.org")
        try await fixture.createRoom(room, members: [Self.alice, Self.bob])
        try await fixture.syncMany([RoomTimeline(room: room, events: [.text("$x", from: Self.alice, "x", age: 3_600_000)], limited: true)], origin: LedgerOrigins.catchUp())
        let before = try await fixture.read { snapshot throws(StoreFailure) in (try LedgerInspection.gapWork(in: snapshot), try LedgerInspection.episodes(in: snapshot)) }
        let gap = try #require(try await fixture.gaps(room).first)

        // Act
        try await fixture.write(LedgerOrigins.gapFill) { txn throws(StoreFailure) in
            try txn.execute(TestGapUnavailable.mark, gap.value, effect: .changes([.timeline: [.room(room)]]))
        }
        let after = try await fixture.read { snapshot throws(StoreFailure) in (try LedgerInspection.gapWork(in: snapshot), try LedgerInspection.episodes(in: snapshot)) }

        // Assert
        #expect(before.0.count == 1)
        #expect(before.1.count == 1)
        #expect(before.0.first?.episode == before.1.first?.id)
        #expect(after.0.isEmpty)
        #expect(after.1.isEmpty)
        await fixture.release()
    }
}

/// Marks a gap `unavailable` as DC does when no fill can progress.
enum TestGapUnavailable: StoreStatement {
    /// The mark.
    case mark

    /// The gap.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE timeline_gap SET fill = 3, last_failure = NULL WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One random catch-up episode: rooms, events, segments, a yield, and gap-fill pages.
struct EpisodeScenario {
    /// One room of the scenario.
    struct Room {
        /// Its ID.
        let id: RoomId
        /// Whether it is a two-member room.
        let direct: Bool
        /// Its events of the response, oldest first.
        let events: [TestEvent]
        /// Whether its timeline is limited (a gap before it, with gap-fill pages).
        let limited: Bool
        /// The segment that delivers it.
        let segment: Int
        /// The events its gap hides, oldest first.
        let hidden: [TestEvent]
    }

    /// The rooms; the last one is in the final segment, as DC's last unit always holds the response's last rooms
    /// (`SegmentCursor`).
    let rooms: [Room]
    /// The number of segments, the last one final.
    let segments: Int
    /// The segment after which the owner yields and the next re-requests from the same `since`, if any.
    let yieldAfter: Int?
    /// Events that mention the user.
    let highlights: Set<EventId>
    /// Events older than 7 days.
    let tooOld: Set<EventId>
    /// Events young enough to be live.
    let live: Set<EventId>

    /// A scenario drawn from `generator`, with at least `minimumSegments` segments.
    init(seed: UInt64, generator: inout SeededGenerator, minimumSegments: Int = 1) {
        segments = Int.random(in: max(1, minimumSegments)...4, using: &generator)
        var highlights = Set<EventId>()
        var tooOld = Set<EventId>()
        var live = Set<EventId>()
        var rooms: [Room] = []
        let liveRoom = Int.random(in: 0..<12, using: &generator)
        for index in 0..<Int.random(in: 4...12, using: &generator) {
            let id = try! RoomId("!r\(seed)_\(index):example.org")
            let direct = Bool.random(using: &generator)
            func event(_ name: String, young: Bool) -> TestEvent {
                let roll = Int.random(in: 0..<10, using: &generator)
                let age: Int64 = young ? 30_000 : roll == 0 ? CatchUpPolicyTests.week + 3_600_000 : Int64.random(in: 180_000...(3 * 24 * 3_600_000), using: &generator)
                let mention = !young && Int.random(in: 0..<5, using: &generator) == 0
                let event = TestEvent.text(name, from: CatchUpPolicyTests.alice, "msg", age: age, mentions: mention ? [LedgerFixture.me] : [])
                if mention {
                    highlights.insert(event.id)
                }
                if age > CatchUpPolicyTests.week {
                    tooOld.insert(event.id)
                }
                if young {
                    live.insert(event.id)
                }
                return event
            }
            var events = (0..<Int.random(in: 1...8, using: &generator)).map { event("$s\(seed)r\(index)e\($0)", young: false) }
            if index == liveRoom && direct {
                events.append(event("$s\(seed)r\(index)live", young: true))
            }
            let limited = Int.random(in: 0..<10, using: &generator) < 3
            let hidden = limited ? (0..<Int.random(in: 1...6, using: &generator)).map { event("$s\(seed)r\(index)h\($0)", young: false) } : []
            rooms.append(Room(id: id, direct: direct, events: events, limited: limited, segment: Int.random(in: 0..<segments, using: &generator), hidden: hidden))
        }
        if let last = rooms.popLast() {
            rooms.append(Room(id: last.id, direct: last.direct, events: last.events, limited: last.limited, segment: segments - 1, hidden: last.hidden))
        }
        self.rooms = rooms
        yieldAfter = segments > 1 && Bool.random(using: &generator) ? Int.random(in: 0..<(segments - 1), using: &generator) : nil
        self.highlights = highlights
        self.tooOld = tooOld
        self.live = live
    }

    /// The segment's origin.
    func origin(_ segment: Int) -> CommitOrigin {
        LedgerOrigins.catchUp(segment == segments - 1 ? .final(index: segment) : .partial(index: segment), since: "episode")
    }

    /// Applies the response, with its yield and re-request.
    func apply(to fixture: LedgerFixture, generator: inout SeededGenerator) async throws {
        let order: [Int] = Array(0..<segments)
        var schedule = order
        if let yieldAfter {
            schedule = Array(order.prefix(yieldAfter + 1)) + order
        }
        for segment in schedule {
            let timelines = rooms.filter { $0.segment == segment }.map { RoomTimeline(room: $0.id, events: $0.events, limited: $0.limited) }
            try await fixture.syncMany(timelines, origin: origin(segment))
        }
    }

    /// Applies the response's segments up to its yield (the first segment when it draws none) with `first`, which then
    /// gives the store up (a kill or a handover: nothing of its memory survives), and the whole response again from
    /// the same `since` with the next owner, which it returns.
    func applyAcrossAnOwnerChange(from first: LedgerFixture) async throws -> LedgerFixture {
        let cut = yieldAfter ?? 0
        for segment in 0...cut {
            try await first.syncMany(timelines(of: segment), origin: origin(segment))
        }
        let next = try await first.reopened()
        for segment in 0..<segments {
            try await next.syncMany(timelines(of: segment), origin: origin(segment))
        }
        return next
    }

    /// The timelines segment `segment` delivers.
    private func timelines(of segment: Int) -> [RoomTimeline] {
        rooms.filter { $0.segment == segment }.map { RoomTimeline(room: $0.id, events: $0.events, limited: $0.limited) }
    }

    /// Fills the limited rooms' gaps with random gap-fill pages, newest first, closing each gap with its last page.
    func fillGaps(_ fixture: LedgerFixture, generator: inout SeededGenerator) async throws {
        for room in rooms where room.limited {
            let pages = Array(room.hidden.randomChunks(using: &generator, maximum: 3).reversed())
            for (index, page) in pages.enumerated() {
                let view = try await fixture.inspect(room.id, events: [], presented: .rowsOnly)
                guard !view.gapWork(of: room.id).isEmpty, let gap = view.gaps[room.id]?.first else {
                    break
                }
                try await fixture.page(room.id, gap: gap, page, closing: index == pages.count - 1, origin: LedgerOrigins.gapFill)
            }
        }
    }

    /// The individual grants of ranking the whole response's catch-up candidates at once.
    func wholeResponseRanking(_ fixture: LedgerFixture, liveSounded: Bool) async throws -> Set<EventId> {
        let view = try await fixture.inspect(rooms.map(\.id), events: rooms.flatMap { $0.events.map(\.id) }, presented: .rowsOnly)
        var candidates: [CatchUpCandidate] = []
        var byKey: [Int64: EventId] = [:]
        for room in rooms {
            guard let nid = view.rooms[room.id] else {
                continue
            }
            for event in room.events where !tooOld.contains(event.id) && !live.contains(event.id) {
                guard let eventNid = view.nids[event.id], let key = view.keys[event.id] else {
                    continue
                }
                byKey[eventNid.value] = event.id
                let highlight: HighlightTweak = highlights.contains(event.id) ? .highlight : .plain
                let sound: SoundTweak = highlight == .highlight || room.direct ? .standard : SoundTweak.none
                candidates.append(
                    CatchUpCandidate(
                        room: nid, subject: eventNid.value, order: key, highlight: highlight, sound: sound, roomSize: room.direct ? .twoMembers : .other,
                        age: EventAge.atReceipt(reportedMilliseconds: event.age, window: .unobserved)))
            }
        }
        let ranking = CatchUpPolicy.standard.rankFinalSegment(candidates, budget: EpisodeBudget(used: 0, perRoom: [:], sound: liveSounded ? .used : .unused))
        return Set(ranking.grants.filter { $0.presentation == .individual }.compactMap { byKey[$0.candidate.subject] })
    }
}

/// What the ledger holds after a scenario step.
struct LedgerSnapshot {
    /// Individual catch-up presents per room.
    let individualByRoom: [RoomId: Int]
    /// Individual catch-up presents overall.
    let individualTotal: Int
    /// Individual presents of gap-fill pages that are not highlights.
    let gapIndividualsNotHighlight: Int
    /// Too-old events that were notified in any form.
    let notifiedTooOld: Int
    /// Catch-up presents with a sound.
    let catchUpSounds: Int
    /// Whether a live present sounded.
    let liveSounded: Bool
    /// Candidates still pending.
    let pending: Int
    /// Notifying candidates neither individual, summarised nor too old.
    let undecided: Int
    /// The response's individually presented catch-up events.
    let responseIndividuals: Set<EventId>
    /// Episode rows left.
    let episodes: Int

    /// Reads the ledger after a step of `scenario`.
    static func read(_ fixture: LedgerFixture, scenario: EpisodeScenario) async throws -> LedgerSnapshot {
        let view = try await fixture.inspect(scenario.rooms.map(\.id), events: scenario.rooms.flatMap { ($0.events + $0.hidden).map(\.id) })
        let presented = view.presented
        var soundByEvent: [Int64: NotificationSound] = [:]
        for row in presented {
            if case .event(_, let event)? = try? row.row.identifier.parts.subject, let request = row.request {
                soundByEvent[event.value] = request.sound
            }
        }
        var byRoom: [RoomId: Int] = [:]
        var total = 0
        var gapNotHighlight = 0
        var notifiedTooOld = 0
        var catchUpSounds = 0
        var liveSounded = false
        var pending = 0
        var undecided = 0
        var responseIndividuals = Set<EventId>()
        for room in scenario.rooms {
            let candidates = view.candidates[room.id] ?? []
            for event in room.events + room.hidden {
                guard let nid = view.nids[event.id], let candidate = candidates.first(where: { $0.event == nid }) else {
                    continue
                }
                let individual = candidate.state == .shown(.individual) || candidate.state == .placeholderShown
                if scenario.live.contains(event.id) {
                    liveSounded = liveSounded || (soundByEvent[nid.value] ?? NotificationSound.none) != NotificationSound.none
                    continue
                }
                if individual {
                    byRoom[room.id, default: 0] += 1
                    total += 1
                    if (soundByEvent[nid.value] ?? NotificationSound.none) != NotificationSound.none {
                        catchUpSounds += 1
                    }
                    if candidate.placement == .notificationGapFill && !scenario.highlights.contains(event.id) {
                        gapNotHighlight += 1
                    }
                    if candidate.placement == .stream {
                        responseIndividuals.insert(event.id)
                    }
                }
                if scenario.tooOld.contains(event.id) && (individual || candidate.state == .summarised) {
                    notifiedTooOld += 1
                }
                switch candidate.state {
                case .pendingCatchUp: pending += 1
                case .shown, .placeholderShown, .summarised, .suppressed(.tooOld): break
                case .awaitingDecryption, .awaitingContext, .withdrawn, .suppressed: undecided += 1
                }
            }
        }
        let episodes = view.episodes.count
        return LedgerSnapshot(
            individualByRoom: byRoom, individualTotal: total, gapIndividualsNotHighlight: gapNotHighlight, notifiedTooOld: notifiedTooOld,
            catchUpSounds: catchUpSounds, liveSounded: liveSounded, pending: pending, undecided: undecided, responseIndividuals: responseIndividuals,
            episodes: episodes)
    }
}
