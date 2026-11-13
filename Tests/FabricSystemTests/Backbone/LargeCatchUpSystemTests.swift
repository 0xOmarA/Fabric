import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Synchronization
import Testing

/// A large catch-up applied by the agent role in bounded units and resumed after halts (backbone 2.1, 2.2; DC 6.3,
/// 6.4; C18, C25, C53; attacks R1-P1, R1-P2, R1-P3) on the in-process rig, at the smallest sizes that cross each bound
/// of `SegmentBudget.standard`: more room events than two room segments hold, and a joined room with more members
/// than one state part holds. A halt is an injected `fail` at a unit's crash point, after which the member is
/// abandoned as a process that died there; the next member starts on the same root. The 40,000-member and
/// 5,000-member scale of BB-A22 is the release report's (`LargeCatchUpReportTests`).
@Suite(.scratchDirectory)
struct LargeCatchUpSystemTests {
    /// BB-A22 at its thresholds plus one. While the agent's machine sleeps, 25 group rooms receive 10 messages each
    /// (250 timeline events, more than two room segments of 100 hold), one of them muted by a push rule, and the
    /// account joins a room of 501 other members (more than a state part's 500), and bob sends three messages
    /// into an encrypted room under a new Megolm session whose key comes in the same response. The response is then exactly seven
    /// units: three room segments, three state parts of the join and the final segment. The first agent halts after
    /// room segment 2 and the second after the last state part, the unit before the final one; after each halt the
    /// stored position is the one from before the catch-up, since it advances only with the final unit. The third
    /// agent applies everything. Across the three, each unit that reached its point is exactly one store transaction
    /// (a halted one committed before its point too), a room segment adds at
    /// most 100 timeline rows and a state part at most 500 member rows; no event is placed twice, the joined room holds
    /// its 503 members, the encrypted messages decrypt with the response's own key, the muted room's messages are never presented while other rooms' are, and no message is
    /// presented twice: no two alerting adds carry the same identifier and text.
    @Test func largeCatchUpAtThresholdsPlusOneResumesAfterAHalt() async throws {
        try await HostRig.with(named: "large-catch-up") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let rooms = try await catchUp.groupRooms(25)
            let crowd = try await LargeCatchUpRooms.crowdedRoom(members: 501, in: catchUp)
            try await catchUp.bob.uploadKeys()
            let encrypted = try await catchUp.bob.createRoom(inviting: [catchUp.account.user.userId], encrypted: true)
            try await catchUp.otherDevice.join(encrypted)
            try await catchUp.bob.sync()
            try await LargeCatchUpRooms.mute(rooms[0], in: catchUp)
            try await rig.time.settle()
            let night = try await RigNight.begin(catchUp, flush: rooms[1], rest: .asleep)
            let before = try catchUp.store.values("SELECT token FROM sync_position")
            let sent = try await RigSends.send(perRoom: 10, rooms: rooms, prefix: "large", in: catchUp)
            var secrets: [EventId] = []
            for index in 0..<3 {
                secrets.append(try await catchUp.bob.send(text: BurstText.text("large secret", index), in: encrypted))
            }
            try await catchUp.bob.invite(catchUp.account.user.userId, to: crowd)
            try await catchUp.otherDevice.join(crowd)
            let first = UnitTally(store: catchUp.store, scope: catchUp.owner.scope)
            catchUp.owner.scope.arm(CrashScopeRule(name: "sync.afterSegment", match: .index(2), action: .fail))

            // Act
            try await night.end(rest: .asleep)
            try await catchUp.owner.abandon()
            let afterSegmentHalt = try catchUp.store.values("SELECT token FROM sync_position")
            let second = try await LargeCatchUpRooms.nextAgent(in: catchUp, halting: CrashScopeRule(name: "sync.afterStatePart", match: .index(5), action: .fail))
            try await second.member.abandon()
            let afterPartHalt = try catchUp.store.values("SELECT token FROM sync_position")
            let third = try await LargeCatchUpRooms.nextAgent(in: catchUp, halting: nil)
            let after = try catchUp.store.values("SELECT token FROM sync_position")
            let units = first.units + second.tally.units + third.tally.units
            let placed = try catchUp.store.placedCount(of: sent.all)
            let doubled = try catchUp.store.integer(
                "SELECT COUNT(*) FROM (SELECT event_nid FROM timeline_item WHERE event_nid IS NOT NULL GROUP BY event_nid HAVING COUNT(*) > 1)")
            let secretBodies = LargeCatchUpRooms.bodies(of: try await third.member.eventStates(secrets, account: catchUp.account.key))
            let joined = try await third.member.probe("room", account: catchUp.account.key, room: crowd).decode(Int64.self, at: "joined")
            let messageAdds = try catchUp.center().adds.of(.event).containing("large r")
            let mutedAdds = messageAdds.containing("large r0 ")
            let alerting = messageAdds.alertingPresentations
            let bounds = UnitBounds(units)

            // Assert
            #expect(!before.isEmpty)
            #expect(afterSegmentHalt == before)
            #expect(afterPartHalt == before)
            #expect(after != before)
            #expect(UnitBounds.kinds(of: third.tally.units) == [.segment, .segment, .segment, .statePart, .statePart, .statePart, .segment])
            #expect(UnitBounds.kinds(of: first.units) == [.segment, .segment, .halted])
            #expect(bounds.unitsNotOneTransaction == 0)
            #expect(bounds.haltedUnitsWithoutACommit == 0)
            #expect(bounds.mostEventsInARoomSegment <= 100)
            #expect(bounds.mostMembersInAStatePart <= 500)
            #expect(placed == 250)
            #expect(doubled == 0)
            #expect(joined == 503)
            #expect(secretBodies == RigTexts.burst("large secret", count: 3))
            #expect(mutedAdds.isEmpty)
            #expect(messageAdds.count > mutedAdds.count)
            #expect(Set(alerting).count == alerting.count)
        }
    }

    /// The bootstrap after the agent, one room past the most a request names: an agent signs a new device of a user in
    /// 26 rooms in (the skeleton leaves each room's snapshot to the bootstrap plan, which the agent role never runs, DC
    /// 6.5) and quits; an app then owns and runs the plan with exactly one `since`-less `/sync` for all 26 rooms, whose
    /// filter names no room (`BootstrapChunk.namedRoomLimit` is 25, and a request line naming hundreds of rooms
    /// outgrows what proxies accept), and every plan row ends `done` with each room holding its two members.
    ///
    /// One request on every server: a room-filtered initial sync costs Synapse the whole account whatever rooms it
    /// names, so pages multiplied that cost, and on a server where pages are cheap one answer costs the app the same to
    /// apply. The answer's size is bounded where it is applied, not by the request: it spills to a file above 4 MiB and
    /// is applied room by room in the stream's units, each its own transaction (`SegmentBudget.standard`; one room
    /// per unit under a lowered budget in `SyncEngineBootstrapTests/bootstrapKilledAt20PointsResumesAndEqualsReference`,
    /// most active first in `BootstrapSingleRequestTests`). At 500 rooms the one answer is 3 to 5 MB (the first-sync
    /// report, `SynapseFirstSyncReportTests`); at 5,000 it is ten times that, still one request and the same units.
    @Test func appAfterTheAgentBootstrapsTheSkeletonsRoomsWithOneRequest() async throws {
        try await HostRig.with(named: "bootstrap-chunks") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let user = try rig.model.registerUser("alice")
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            let firstDevice = try InProcessPeer(connection: rig.server, account: user)
            var rooms: [RoomId] = []
            for _ in 0..<26 {
                let room = try await bob.createRoom(inviting: [user.userId], encrypted: false)
                try await firstDevice.join(room)
                rooms.append(room)
            }
            let agent = try await rig.launch(.agent)
            let device = try rig.model.addDevice(for: user)
            let account = try await FlowingState.provision(device, through: agent)
            _ = try await agent.waitForOwning(account)
            try await rig.time.settle()
            let pendingAtTheAgent = try await agent.probe("bootstrapPlan", account: account).decode([Int64].self, at: "states")
            _ = try await agent.quit()
            let syncsBefore = rig.server.exchanges(matching: .sync).count

            // Act
            let app = try await rig.launch(.app)
            _ = try await app.waitForOwning(account)
            try await rig.time.settle()
            let plan = try await app.probe("bootstrapPlan", account: account).decode([Int64].self, at: "states")
            let chunks = rig.server.sincelessSyncs(after: syncsBefore)
            var joined: [Int64] = []
            for room in rooms {
                joined.append(try await app.probe("room", account: account, room: room).decode(Int64.self, at: "joined"))
            }

            // Assert
            #expect(pendingAtTheAgent.count == 26)
            #expect(!pendingAtTheAgent.contains(LargeCatchUpRooms.planDone))
            #expect(plan == [Int64](repeating: LargeCatchUpRooms.planDone, count: 26))
            #expect(chunks.count == 1)
            #expect(chunks.allSatisfy { ($0.request.queryValue("filter") ?? "").contains("\"rooms\"") == false })
            #expect(joined == [Int64](repeating: 2, count: 26))
        }
    }
}

/// The bounds a large catch-up's units kept, read from their tallies.
struct UnitBounds: Sendable, Equatable {
    /// Units that reached their point in other than exactly one store transaction.
    let unitsNotOneTransaction: Int
    /// Halted units that committed nothing before their point.
    let haltedUnitsWithoutACommit: Int
    /// The most timeline rows one unit that is not a state part added.
    let mostEventsInARoomSegment: Int64
    /// The most member rows one state part added.
    let mostMembersInAStatePart: Int64

    /// The bounds of `units`.
    init(_ units: [UnitCount]) {
        var notOne = 0
        var haltedEmpty = 0
        var events: Int64 = 0
        var members: Int64 = 0
        for unit in units {
            switch unit.kind {
            case .halted:
                haltedEmpty += unit.commits >= 1 ? 0 : 1
                events = max(events, unit.events)
            case .segment:
                notOne += unit.commits == 1 ? 0 : 1
                events = max(events, unit.events)
            case .statePart:
                notOne += unit.commits == 1 ? 0 : 1
                members = max(members, unit.members)
            }
        }
        unitsNotOneTransaction = notOne
        haltedUnitsWithoutACommit = haltedEmpty
        mostEventsInARoomSegment = events
        mostMembersInAStatePart = members
    }

    /// The kinds of `units`, in order.
    static func kinds(of units: [UnitCount]) -> [UnitKind] {
        var kinds: [UnitKind] = []
        for unit in units {
            kinds.append(unit.kind)
        }
        return kinds
    }
}

/// An agent of a large catch-up and the tally of its units.
struct TalliedAgent: Sendable {
    /// The member.
    let member: RigHost
    /// Its units.
    let tally: UnitTally
}

/// The rooms of the large catch-up.
enum LargeCatchUpRooms {
    /// `bootstrap_plan.state` of a room whose snapshot is applied.
    static let planDone: Int64 = 3

    /// A room bob made with `members` other users joined, which the account is not in yet.
    static func crowdedRoom(members: Int, in catchUp: CatchUpRig) async throws -> RoomId {
        let room = try await catchUp.bob.createRoom(encrypted: false)
        for index in 0..<members {
            let member = try InProcessPeer(connection: catchUp.rig.server, account: try catchUp.rig.model.registerUser("crowd\(index)"))
            try await catchUp.bob.invite(member.userId, to: room)
            try await member.join(room)
        }
        return room
    }

    /// The decrypted bodies of `states`, in order (absent for one that did not decrypt).
    static func bodies(of states: [EventState]) -> [String?] {
        var bodies: [String?] = []
        for state in states {
            bodies.append(state.body)
        }
        return bodies
    }

    /// Mutes `room` for the account, as another client of the user does: an override rule matching the room with no
    /// actions, in `m.push_rules` written at the server (the spec's defaults fill every other rule).
    static func mute(_ room: RoomId, in catchUp: CatchUpRig) async throws {
        try await mute([room], in: catchUp)
    }

    /// Writes the account's `m.push_rules` at the server with `overrides` as its only server rules, as another client
    /// of the user does; Fabric fills the spec's predefined rules in and learns the write from its next `/sync`.
    static func writeRules(_ overrides: [JSONValue], in catchUp: CatchUpRig) async throws {
        let user = catchUp.account.user
        let rules: JSONValue = ["global": ["override": .array(overrides)]]
        let request = ServerRequest(
            .put, "/_matrix/client/v3/user/\(RigPath.segment(user.userId.rawValue))/account_data/m.push_rules", body: .bytes(rules.encoded()),
            caller: .bearer(user.accessToken))
        guard case .answered(let answer) = await catchUp.rig.server.exchange(request), answer.status == 200 else {
            throw RigCatchUpFailure.refused("m.push_rules")
        }
    }

    /// Launches the next agent with the account's `/sync`s held, tallies its units, arms `halting` in its crash world
    /// when given, then releases the `/sync`s and settles: the agent has done all it does with the catch-up response.
    static func nextAgent(in catchUp: CatchUpRig, halting: CrashScopeRule?) async throws -> TalliedAgent {
        let rig = catchUp.rig
        rig.model.holdSyncs(of: catchUp.account.user)
        let agent = try await rig.launch(.agent)
        _ = try await agent.waitForOwning(catchUp.account.key)
        try await rig.time.settle()
        let tally = UnitTally(store: catchUp.store, scope: agent.scope)
        if let halting {
            agent.scope.arm(halting)
        }
        rig.model.releaseSyncs(of: catchUp.account.user)
        try await catchUp.settlePresented()
        return TalliedAgent(member: agent, tally: tally)
    }
}

/// What each sync unit of a member's catch-up wrote, read at its crash points (`CrashScopeRule.observe`): the
/// store's timeline and member rows at `sync.beforeCommit` and again at the next `store.afterCommit`, the account
/// store commits in between and up to the unit's own point, and the unit's kind from that point (`halted` for a unit
/// whose point an injected `fail` took instead).
final class UnitTally: Sendable {
    /// The store.
    private let store: StoreRows
    /// The units so far.
    private let state = Mutex(UnitTallyState())

    /// A tally over `store` of the units of the member whose crash world is `scope`, armed there now; rules armed
    /// after it on the same points win (a scope applies the last matching rule).
    init(store: StoreRows, scope: CrashScope) {
        self.store = store
        scope.arm(CrashScopeRule(name: "sync.beforeCommit", match: .every, action: .observe { [weak self] _ in self?.unitBegins() }))
        scope.arm(CrashScopeRule(name: "store.afterCommit", match: .every, action: .observe { [weak self] _ in self?.committed() }))
        scope.arm(CrashScopeRule(name: "sync.afterSegment", match: .every, action: .observe { [weak self] _ in self?.unitEnded(.segment) }))
        scope.arm(CrashScopeRule(name: "sync.afterStatePart", match: .every, action: .observe { [weak self] _ in self?.unitEnded(.statePart) }))
    }

    /// The units in commit order.
    var units: [UnitCount] {
        state.withLock { state in state.units + (state.open.map { [$0.unit(.halted)] } ?? []) }
    }

    /// A unit's transaction is about to run.
    private func unitBegins() {
        let start = Self.reading(store)
        state.withLock { state in
            if let open = state.open {
                state.units.append(open.unit(.halted))
            }
            state.open = OpenUnit(start: start)
        }
    }

    /// An account-store transaction committed.
    private func committed() {
        let needsReading = state.withLock { state -> Bool in
            guard var open = state.open else {
                return false
            }
            open.commits += 1
            state.open = open
            return open.end == nil
        }
        guard needsReading else {
            return
        }
        let end = Self.reading(store)
        state.withLock { $0.open?.end = end }
    }

    /// The open unit's point was reached.
    private func unitEnded(_ kind: UnitKind) {
        state.withLock { state in
            guard let open = state.open else {
                return
            }
            state.units.append(open.unit(kind))
            state.open = nil
        }
    }

    /// The timeline and member rows now; zero for a count the store does not answer.
    private static func reading(_ store: StoreRows) -> StoreReading {
        StoreReading(
            events: (try? store.integer("SELECT COUNT(*) FROM timeline_item WHERE event_nid IS NOT NULL")) ?? 0,
            members: (try? store.integer("SELECT COUNT(*) FROM room_member")) ?? 0)
    }
}

/// A `UnitTally`'s state.
private struct UnitTallyState {
    /// The units whose point was reached or that halted.
    var units: [UnitCount] = []
    /// The unit under way.
    var open: OpenUnit?
}

/// A unit under way.
private struct OpenUnit {
    /// The rows before its transaction.
    let start: StoreReading
    /// The rows after its transaction, once committed.
    var end: StoreReading?
    /// Account-store commits since it began.
    var commits = 0

    /// The unit as counted, of `kind`.
    func unit(_ kind: UnitKind) -> UnitCount {
        let end = end ?? start
        return UnitCount(kind: kind, events: end.events - start.events, members: end.members - start.members, commits: commits)
    }
}

/// Timeline and member rows of a store at one moment.
private struct StoreReading {
    /// Timeline rows of events.
    let events: Int64
    /// Member rows.
    let members: Int64
}

/// One sync unit's writes.
struct UnitCount: Sendable, Equatable {
    /// A room segment, a state part, or a unit an injected `fail` halted at its point.
    let kind: UnitKind
    /// Timeline rows its transaction added.
    let events: Int64
    /// Member rows its transaction added.
    let members: Int64
    /// Account-store commits from its start to its point.
    let commits: Int
}

/// The kind of a sync unit by its crash point.
enum UnitKind: Sendable, Equatable {
    /// `sync.afterSegment`.
    case segment
    /// `sync.afterStatePart`.
    case statePart
    /// An injected `fail` took its point.
    case halted
}
