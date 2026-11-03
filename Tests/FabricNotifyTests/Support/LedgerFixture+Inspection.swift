import FabricCore
import FabricNotify
import FabricStore
import FabricSync

/// Everything a property test checks after a step, read in one snapshot (`LedgerFixture.inspect`): one reader hop
/// per step instead of one per event, and every value from the same committed state, so a check never compares rows
/// of two different commits.
struct LedgerView: Sendable {
    /// The event integers of the inspected events that are stored.
    let nids: [EventId: EventNid]
    /// The main-sequence keys of the inspected events that are placed in a sequence.
    let keys: [EventId: [UInt8]]
    /// The room integers of the inspected rooms that are interned.
    let rooms: [RoomId: RoomNid]
    /// Each inspected room's candidates.
    let candidates: [RoomId: [LedgerCandidate]]
    /// Each inspected room's horizon, when it has one.
    let horizons: [RoomId: LedgerHorizon]
    /// Each inspected room's main-sequence events, oldest first.
    let mainEvents: [RoomId: [EventNid]]
    /// Each inspected room's main-sequence items, oldest first.
    let mainItems: [RoomId: [TestMainItem]]
    /// Each inspected room's main gaps, oldest first.
    let gaps: [RoomId: [GapID]]
    /// Each inspected room's quarantine alert row, when it has one.
    let quarantineAlerts: [RoomId: LedgerAlert]
    /// Every presented row, with its request when the view was read `withRequests`.
    let presented: [PresentedNotification]
    /// Every gap-work row.
    let gapWork: [LedgerGapWork]
    /// Every episode row.
    let episodes: [LedgerEpisode]

    /// The candidate of `event` in `room`, when it has one.
    func candidate(_ room: RoomId, _ event: EventId) -> LedgerCandidate? {
        guard let nid = nids[event] else {
            return nil
        }
        return candidates[room]?.first { $0.event == nid }
    }

    /// The number of candidates of `event` in `room`.
    func candidateCount(_ room: RoomId, _ event: EventId) -> Int {
        guard let nid = nids[event] else {
            return 0
        }
        return candidates[room]?.filter { $0.event == nid }.count ?? 0
    }

    /// The presented rows of `event`'s subject, of any revision state.
    func presented(of event: EventId) -> [PresentedNotification] {
        guard let nid = nids[event] else {
            return []
        }
        return presented.filter { row in
            guard case .event(_, let subject)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return subject == nid
        }
    }

    /// The number of candidates of each event of `room`, counted in one pass over its candidates: for a property
    /// test that checks every event after every step.
    func candidateCounts(of room: RoomId) -> [EventNid: Int] {
        var counts: [EventNid: Int] = [:]
        for candidate in candidates[room] ?? [] {
            if let event = candidate.event {
                counts[event, default: 0] += 1
            }
        }
        return counts
    }

    /// The number of presented rows of each event subject, of any revision state, counted in one pass over the rows
    /// (each identifier parsed once): for a property test that checks every event after every step.
    func presentedCounts() -> [EventNid: Int] {
        var counts: [EventNid: Int] = [:]
        for row in presented {
            if case .event(_, let subject)? = try? row.row.identifier.parts.subject {
                counts[subject, default: 0] += 1
            }
        }
        return counts
    }

    /// The presented rows of alerts (quarantine, verification, failed replies) still pending or delivered.
    var liveAlerts: [PresentedNotification] {
        presented.filter { row in
            guard case .alert? = try? row.row.identifier.parts.subject else {
                return false
            }
            return row.row.state == .pending || row.row.state == .delivered
        }
    }

    /// The gap-work rows of `room`.
    func gapWork(of room: RoomId) -> [LedgerGapWork] {
        guard let nid = rooms[room] else {
            return []
        }
        return gapWork.filter { $0.room == nid }
    }
}

/// A `LedgerView` with DC's unread counts of its rooms from the same snapshot, for tests that compare the two.
struct CountedView: Sendable {
    /// The ledger's rows.
    let view: LedgerView
    /// The counts of each room, in the order the rooms were named.
    let counts: [RoomCountsReading]
}

/// How much of each presented row a `LedgerView` reads.
enum PresentedDetail: Sendable {
    /// The row and its decoded request (the text, sound and category a test checks).
    case withRequests
    /// The row only: its identifier, state and revision, without opening its sealed payload, for property tests that
    /// count rows after every step.
    case rowsOnly
}

extension LedgerFixture {
    /// What one snapshot shows of `rooms` and `events`: see `LedgerView`.
    func inspect(_ rooms: [RoomId], events: [EventId], presented detail: PresentedDetail = .withRequests) async throws -> LedgerView {
        try await read { snapshot throws(StoreFailure) in try LedgerView(rooms: rooms, events: events, presented: detail, in: snapshot) }
    }

    /// What one snapshot shows of `room` and `events`.
    func inspect(_ room: RoomId, events: [EventId], presented detail: PresentedDetail = .withRequests) async throws -> LedgerView {
        try await inspect([room], events: events, presented: detail)
    }
}

extension LedgerView {
    /// Reads the view of `rooms` and `events` in `snapshot`, with the presented rows' requests as `detail` says.
    init(rooms ids: [RoomId], events: [EventId], presented detail: PresentedDetail = .withRequests, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure)
    {
        var nids: [EventId: EventNid] = [:]
        var keys: [EventId: [UInt8]] = [:]
        for event in events {
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                continue
            }
            nids[event] = reference.nid
            if let key = try snapshot.query(TestItemKeyQuery.ofEvent, reference.nid).first {
                keys[event] = key
            }
        }
        var rooms: [RoomId: RoomNid] = [:]
        var candidates: [RoomId: [LedgerCandidate]] = [:]
        var horizons: [RoomId: LedgerHorizon] = [:]
        var mainEvents: [RoomId: [EventNid]] = [:]
        var mainItems: [RoomId: [TestMainItem]] = [:]
        var gaps: [RoomId: [GapID]] = [:]
        var alerts: [RoomId: LedgerAlert] = [:]
        for room in ids {
            candidates[room] = try LedgerInspection.candidates(of: room, in: snapshot)
            horizons[room] = try LedgerInspection.horizon(of: room, in: snapshot)
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                continue
            }
            rooms[room] = nid
            mainEvents[room] = try snapshot.query(TestMainEventsQuery.ofRoom, nid).map { try! EventNid($0) }
            mainItems[room] = try snapshot.query(TestMainItemsQuery.ofRoom, nid)
            gaps[room] = try snapshot.query(TestGapsQuery.ofRoom, nid).map { try! GapID($0) }
            alerts[room] = try LedgerInspection.alert(.room(nid), in: snapshot)
        }
        var presented: [PresentedNotification] = []
        for row in try LedgerInspection.presented(in: snapshot) {
            switch detail {
            case .withRequests: presented.append(PresentedNotification(row: row, request: try LedgerInspection.request(of: row, in: snapshot)))
            case .rowsOnly: presented.append(PresentedNotification(row: row, request: nil))
            }
        }
        self.init(
            nids: nids, keys: keys, rooms: rooms, candidates: candidates, horizons: horizons, mainEvents: mainEvents, mainItems: mainItems, gaps: gaps,
            quarantineAlerts: alerts, presented: presented, gapWork: try LedgerInspection.gapWork(in: snapshot), episodes: try LedgerInspection.episodes(in: snapshot))
    }
}
