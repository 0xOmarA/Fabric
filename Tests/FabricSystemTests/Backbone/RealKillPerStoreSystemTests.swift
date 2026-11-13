import FabricCore
import FabricJSON
import FabricSQLite
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The account store's one real `SIGKILL` (docs/TESTING.md rule 5; lint L25 `store:accountStore`; BB-A2's kill clause).
/// Every other crash test of the account store halts a crash world in process at its boundaries (`CrashMatrix`); this
/// one checks, with a real process and the kernel's locks, that a kill between two segments of a catch-up leaves what
/// such a halt leaves and hands the account over as the design says. The inbox, the registry and `agent.sqlite` have
/// their own (`RealKillParityTests`).
@Suite(.scratchDirectory)
struct RealKillPerStoreSystemTests {
    /// BB-A2's `SIGKILL` clause during a handover: six rooms each hold a large message, so the agent's first sync
    /// response is applied in three segments of two rooms (`SegmentBudget`'s 128 KiB of event bytes per segment). The
    /// agent owns, ignores the app's yield request (`--ignore-yields`), and its first `/sync` is held at its listener
    /// until the app waits for the account; the app is then stopped, the response let go, and the agent dies by
    /// `SIGKILL` at `sync.afterSegment(1)`.
    ///
    /// The store it leaves is what the in-process halt at that boundary leaves: a sound file with no position (the
    /// position is committed only with the final segment) and, room by room, exactly the rows of the two committed
    /// segments. A first response is applied most active room first (DC 6.5, "Activity order at bootstrap"), so those
    /// are the rooms of the four newest messages, and the two oldest rooms have no row at all. The order is the
    /// messages' own: the activity rank clamps a timestamp to the response's `Date` (rooms whose timestamps it clamps
    /// tie and go by room ID), which the agent's listener takes from its virtual clock (the whole second it opened at,
    /// after every message was sent, plus the virtual time since), and the rig moves that clock 2 s on before the agent
    /// asks, so no message is clamped. Each committed room holds
    /// what the skeleton request selects of it (DC 6.2, `skeleton(.initialLogin)`): its current state of the selected
    /// types as the server holds it, event for event, its last timeline event (the message) and its two joined
    /// members; nothing of another room and no partial room. Once resumed, the app acquires on the lock's release with
    /// exactly the next generation and no clock advance, and holds each of the six messages exactly once.
    @Test func accountStoreKilledBetweenSegmentsHandsOverWithTheNextGeneration() async throws {
        try await ProcessRig.with(storeSyncs: .declared) { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            var rooms: [RoomId] = []
            var messages: [EventId] = []
            for index in 0..<6 {
                let room = try await rig.room(createdBy: bob, joining: [alice])
                rooms.append(room)
                messages.append(try await rig.post(CatchUpMessage.body(index), to: room, as: bob, transaction: "catch-up-\(index)"))
            }
            let agent = try await rig.launch(
                .agent, crashPoints: [CrashPointRule(name: "sync.afterSegment", index: .exactly(1), action: .terminate)],
                arguments: ["--ignore-yields", "true"])
            _ = try await agent.listener.addRule(
                ProxyMatch(path: SystemSync.any.path, since: .absent), .hold(name: "catch-up", until: .release))
            try await agent.listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            try await rig.advance(by: .seconds(2))
            let account = try await rig.signIn(alice, through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let app = try await rig.launch(.app)
            try await rig.settle()
            try await rig.stop(app)

            // Act
            let batchesBefore = agent.endedSyncBatches
            let released = try await agent.listener.release(name: "catch-up")
            let killed = try await agent.diesBeforeItsNextSyncBatchEnds(after: batchesBefore)
            try #require(killed, "the agent applied the response without dying at sync.afterSegment(1)")
            let left = try AccountStoreRows.read(account.key, root: rig.root, into: try TestScratch.newFolder(named: "killed-store"))
            try await rig.resume(app)
            let next = try await app.waitForOwning(account.key, after: first)
            try await rig.settle()
            let placed = try await app.eventStates(messages, account: account.key)
            var halted: [RoomRows] = []
            for index in 2..<6 {
                halted.append(try await RoomRows.skeleton(of: rooms[index], message: messages[index], members: [alice, bob], rig: rig))
            }
            let committed = rooms[2...].map(\.rawValue)

            // Assert
            #expect(released == 1)
            #expect(left.integrity == ["ok"])
            #expect(left.token == nil)
            #expect(left.messages == Set(messages[2...].map(\.rawValue)))
            #expect(Set(left.rooms.keys) == Set(committed), "rooms the killed store holds rows of: \(left.rooms.keys.sorted())")
            #expect(committed.map { left.rooms[$0] } == halted)
            #expect(next == first + 1)
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first])
            #expect(placed.map(\.event) == messages.map(\.rawValue))
            #expect(placed.map(\.placements) == [1, 1, 1, 1, 1, 1])
            #expect(rig.launched.map(\.storeSyncs) == rig.launched.map { _ in "declared" })
        }
    }
}

extension ProcessRigHost {
    /// How many sync batches the host reported ended so far (its `activity` events, PN 4.4).
    fileprivate var endedSyncBatches: Int {
        events(named: "activity").filter(Self.isEndedSyncBatch).count
    }

    /// Whether the host dies at its armed crash point before it reports the end of a sync batch beyond the first
    /// `ended`: `true` when it was killed there (`waitForCrashPoint()`), `false` when such a batch ended first (the
    /// point was never reached), so a host that applies the whole response fails the test instead of waiting for good.
    fileprivate func diesBeforeItsNextSyncBatchEnds(after ended: Int) async throws -> Bool {
        var seen = 0
        do {
            _ = try await next(event: "activity") { data in
                guard Self.isEndedSyncBatch(data) else {
                    return false
                }
                seen += 1
                return seen > ended
            }
        } catch {
            return try await waitForCrashPoint()
        }
        return false
    }

    /// Whether `data` is an `activity` event's end of a sync batch.
    private static func isEndedSyncBatch(_ data: JSONView) -> Bool {
        (try? data.decode(String.self, at: "work")) == "syncBatch" && (try? data.decode(String.self, at: "state")) == "ended"
    }

    /// Whether `event` is the end of a sync batch.
    private static func isEndedSyncBatch(_ event: PeerEvent) -> Bool {
        isEndedSyncBatch(event.data)
    }
}

/// The large messages of the catch-up: 48,000 bytes of body each, so two rooms fill one segment's 128 KiB of event
/// bytes and six rooms take three segments.
private enum CatchUpMessage {
    /// The body of the message of room `index`.
    static func body(_ index: Int) -> String {
        "catch-up \(index) " + String(repeating: "x", count: 48_000)
    }
}

/// What a stopped root's account store holds, read from a copy of its files (the database, its log and its shared-memory
/// index) taken while no process of the root runs, opened as a successor opens it: the rows the kill clause compares,
/// by ID, with the sealed columns left out (two writes of one store seal alike rows differently).
private struct AccountStoreRows: Sendable {
    /// `PRAGMA integrity_check`'s rows.
    let integrity: [String]
    /// The stored `next_batch`, `nil` while none was committed.
    let token: String?
    /// The event IDs of the stored `m.room.message` events.
    let messages: Set<String>
    /// The rows of every room that has an event, a state row or a member row, by room ID.
    let rooms: [String: RoomRows]

    /// Copies `account`'s store files under `root` into `folder` and reads the copy.
    static func read(_ account: AccountKey, root: URL, into folder: URL) throws -> AccountStoreRows {
        let source = root.appending(path: "accounts/\(account.rawValue)", directoryHint: .isDirectory)
        for name in ["store.sqlite", "store.sqlite-wal", "store.sqlite-shm"] {
            let file = source.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.copyItem(at: file, to: folder.appending(path: name, directoryHint: .notDirectory))
            }
        }
        let connection = try SQLiteConnection(path: folder.appending(path: "store.sqlite").path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let events = try rows(
            connection,
            """
            SELECT r.room_id, e.event_id || ' ' || v.type || ' ' || coalesce(v.state_key, '-') FROM event v
            JOIN event_ref e ON e.event_nid = v.event_nid JOIN room_ref r ON r.room_nid = v.room_nid
            """)
        let state = try rows(
            connection,
            """
            SELECT r.room_id, s.type || ' ' || s.state_key || ' ' || e.event_id FROM room_state s
            JOIN event_ref e ON e.event_nid = s.event_nid JOIN room_ref r ON r.room_nid = s.room_nid
            """)
        let members = try rows(
            connection,
            "SELECT r.room_id, m.user_id || ' ' || m.membership FROM room_member m JOIN room_ref r ON r.room_nid = m.room_nid")
        let roomIDs = Set(events.keys).union(state.keys).union(members.keys)
        return AccountStoreRows(
            integrity: try column(connection, "PRAGMA integrity_check"),
            token: try column(connection, "SELECT token FROM sync_position WHERE token IS NOT NULL").first,
            messages: Set(try column(connection, "SELECT e.event_id FROM event v JOIN event_ref e ON e.event_nid = v.event_nid WHERE v.type = 'm.room.message'")),
            rooms: Dictionary(
                uniqueKeysWithValues: roomIDs.map { room in
                    (room, RoomRows(events: events[room, default: []].sorted(), state: state[room, default: []].sorted(), members: members[room, default: []].sorted()))
                }))
    }

    /// The text column of every row `sql` returns.
    private static func column(_ connection: SQLiteConnection, _ sql: String) throws -> [String] {
        let statement = try connection.prepareUncached(sql)
        var values: [String] = []
        while try statement.step() == .row {
            if case .text(let value) = statement.column(at: 0) {
                values.append(value)
            }
        }
        return values
    }

    /// The second text column of every row `sql` returns, grouped by its first (a room ID).
    private static func rows(_ connection: SQLiteConnection, _ sql: String) throws -> [String: [String]] {
        let statement = try connection.prepareUncached(sql)
        var grouped: [String: [String]] = [:]
        while try statement.step() == .row {
            if case .text(let room) = statement.column(at: 0), case .text(let row) = statement.column(at: 1) {
                grouped[room, default: []].append(row)
            }
        }
        return grouped
    }
}

/// One room's rows in an account store, each as text naming its IDs, sorted.
private struct RoomRows: Sendable, Equatable, CustomStringConvertible {
    /// `<event ID> <type> <state key or ->` of every stored event.
    let events: [String]
    /// `<type> <state key> <event ID>` of every current state row.
    let state: [String]
    /// `<user ID> <membership code>` of every member row.
    let members: [String]

    /// The state types the first request of a new store selects (DC 6.2, `skeleton(.initialLogin)`; its members are
    /// lazy-loaded, which here keeps both, the timeline's sender and the account).
    static let skeletonStateTypes: Set<String> = [
        "m.room.create", "m.room.name", "m.room.avatar", "m.room.canonical_alias", "m.room.topic", "m.room.encryption", "m.room.tombstone",
        "m.room.join_rules", "m.room.history_visibility", "m.room.power_levels", "m.room.member", "m.space.child", "m.space.parent",
        "m.room.server_acl", "m.room.policy",
    ]

    /// The rows a halt after `room`'s segment leaves of it: the server's current state of the skeleton's types, its
    /// last timeline event `message` (the response's timeline limit is 1) and `members`, each joined.
    static func skeleton(of room: RoomId, message: EventId, members: [TestAccount], rig: ProcessRig) async throws -> RoomRows {
        let state = try await rig.state(of: room, as: members[0]).filter { skeletonStateTypes.contains($0.type) }
        return RoomRows(
            events: (state.map { "\($0.event) \($0.type) \($0.stateKey)" } + ["\(message.rawValue) m.room.message -"]).sorted(),
            state: state.map { "\($0.type) \($0.stateKey) \($0.event)" }.sorted(),
            members: members.map { "\($0.userID.rawValue) \(Membership.join.rawValue)" }.sorted())
    }

    /// The three lists, for a failure message.
    var description: String {
        "events \(events), state \(state), members \(members)"
    }
}
