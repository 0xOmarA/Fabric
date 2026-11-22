import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The app role's launch path (ES 1.9, C83, C74): the first frame is drawn from the store before the runtime starts.
///
/// In process, over the production composition (`AppScene`) on its manual clock: the in-process homeserver logs every
/// request the request coordinator starts, so "no request before the first frame" is a count at the server, and the
/// store is read back for decryption results, so "no decryption" is a property of the data, not of a mock. Every wait
/// ends at an event or fails as soon as the scene is at rest.
@MainActor
@Suite(.scratchDirectory)
struct LaunchPathTests {
    /// C83, C74: launching on an account of 30 rooms whose selected room holds a Megolm message this device never got
    /// the key for draws the first frame (the 30 rooms in the list, the selected room's window in the timeline, the
    /// encrypted message as awaiting decryption) with zero requests at the wire and zero decryption results in the
    /// store; only after the first frame does the runtime start, and then requests do leave.
    @Test func firstFrameMakesZeroRequestsAndZeroDecryptCalls() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let rooms = try (0..<30).map { SceneRoom(room: try RoomId("!launch\($0):fabric.test"), name: "Room \($0)") }
        try await scene.join(rooms, in: account.key)
        let selected = rooms[0].room
        let encrypted = try EventId("$encrypted:fabric.test")
        try await scene.sync(
            [.text("$clear:fabric.test", in: selected, body: "hello", at: 1_700_000_100_000), .encrypted(encrypted.rawValue, in: selected, at: 1_700_000_200_000)],
            in: account.key)
        try await scene.select(selected, of: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let requestsAtFirstFrame = scene.requestsAtMilestones.requests(at: "firstFrame")
        let roomsAtFirstFrame = composition.window?.session?.list.displayed.count
        let encryptedRow = composition.window?.timeline.displayed.first { $0.id == .item(.event(encrypted)) }?.content
        let decryptedAtFirstFrame = try await scene.read(account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(DecryptedEventCount.all, NoBindings()).first ?? -1
        }
        await scene.settle { scene.milestones.index(of: "runtimeStarted") != nil && !scene.serverRequests.isEmpty }
        let order = (scene.milestones.index(of: "firstFrame"), scene.milestones.index(of: "runtimeStarted"))
        let requestsAfter = scene.serverRequests.count
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(requestsAtFirstFrame == 0)
        #expect(roomsAtFirstFrame == 30)
        #expect(decryptedAtFirstFrame == 0)
        #expect(Self.isAwaitingDecryption(encryptedRow))
        #expect((order.0 ?? Int.max) < (order.1 ?? Int.min))
        #expect(requestsAfter >= 1)
        #expect(end == .quit)
    }

    /// A window no display shows (hidden, minimized, covered, on another Space) gets no display refresh. The launch waits
    /// `AppComposition.firstFrameDeadline` for one and then starts the runtime without it: before the deadline nothing
    /// starts and no request leaves, at the deadline the runtime starts and requests leave, and no refresh ever ran. The
    /// engine never depends on the window being visible.
    @Test func aWindowNoDisplayShowsStartsTheRuntimeAtTheDeadline() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        _ = await scene.rest()
        let startedBeforeTheDeadline = scene.milestones.index(of: "runtimeStarted") != nil
        let requestsBeforeTheDeadline = scene.serverRequests.count
        await scene.time.advance(by: AppComposition.firstFrameDeadline)
        await scene.settle { scene.milestones.index(of: "runtimeStarted") != nil && !scene.serverRequests.isEmpty }
        let refreshes = scene.frames.sources.map(\.refreshes)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(!startedBeforeTheDeadline)
        #expect(requestsBeforeTheDeadline == 0)
        #expect(scene.milestones.index(of: "runtimeStarted") != nil)
        #expect(refreshes.allSatisfy { $0 == 0 })
        #expect(end == .quit)
    }

    /// The launch's first-frame deadline is work of the composition, counted in the scene's activity: once the launch
    /// rests at its gate with no refresh, the deadline's sleep is parked on the scene's clock, `firstFrameDeadline`
    /// ahead, by a tracked task, so the rest waited for it and the advance that follows reaches it. A composition built
    /// outside the activity (as the app and every test build it) ran the deadline as a plain task, which the rest did
    /// not wait for: its sleep had no task label, and it could park only after an advance had already moved the clock.
    @Test func theFirstFrameDeadlineSleepsAsATrackedTaskOfTheComposition() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()

        // Act
        let launched = scene.time.continuous.now.offset
        let run = scene.launch(composition)
        _ = await scene.rest()
        let now = scene.time.continuous.now.offset
        let sleepers = scene.time.continuous.sleepers
        let phase = composition.phase
        // The deadline counts from the launch; the covered window's frame ticks may move the clock while it waits.
        let deadlines = sleepers.filter { $0.deadline - launched == AppComposition.firstFrameDeadline }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(deadlines.count == 1, "phase \(phase), sleeping: \(sleepers.map { "\($0.label ?? "unlabelled") in \($0.deadline - now)" })")
        #expect(deadlines.first?.label != nil, "\(deadlines)")
        #expect(end == .quit)
    }

    /// A quit while the launch still waits for its first frame ends the run at once, without a refresh and without
    /// waiting for the launch's deadline (the clock does not move): the runtime is never started and no request leaves.
    @Test func aQuitBeforeAnyRefreshEndsTheRunAtOnceWithoutStartingTheRuntime() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()
        let run = scene.launch(composition)
        _ = await scene.rest()
        let clockBefore = scene.time.continuous.now

        // Act
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(end == .quit)
        #expect(scene.time.continuous.now == clockBefore)
        #expect(scene.milestones.index(of: "runtimeStarted") == nil)
        #expect(scene.serverRequests.isEmpty)
        #expect(scene.frames.sources.allSatisfy { $0.refreshes == 0 })
    }

    /// ES-B1: a launch on just over two pages of cached rooms (and, as a reference, on just over one page) draws its
    /// first frame with exactly one page of rooms, zero requests at the wire and zero decryption results in the store,
    /// and runs the account store's fixed list of statements before it, each as often at two pages as at one: the room
    /// list's page and, per room on that page, its summary and latest message. Every statement takes the same steps at
    /// both sizes except the spaces rail's read of the top-level spaces, which walks the room list until it has its page
    /// of spaces (CR-W13-145). The existing latest-event statement gains one refusal column. Clear previews skip
    /// the two decryption probes they used to run for each room, so the fixed list gets smaller.
    @Test func firstFrameOnTwoPagesOfRoomsRunsTheStatementsOfOnePageAndNoRequest() async throws {
        // Arrange
        let small = RoomListModel.pageRows + 1
        let large = 2 * small

        // Act
        let reference = try await LaunchWork.launch(onRooms: small)
        let measured = try await LaunchWork.launch(onRooms: large)

        // Assert
        #expect(reference.roomsShown == RoomListModel.pageRows)
        #expect(reference.runs == LaunchWork.statements)
        #expect(measured == reference)
        #expect(measured.requests == 0)
        #expect(measured.decryptions == 0)
    }

    /// An unreadable message in the room shown at launch names no remedy at the first frame, since the account's security
    /// overview is read only after it (ES-B1); once the window follows it, the row's remedies are the account's: it has no
    /// key storage (an earlier run's sync stored the stream position key storage is read at), so Import Keys… is offered.
    /// A window that never starts following leaves them unknown.
    @Test func anUnreadableRowShownAtTheFirstFrameGetsItsRemediesAfterIt() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let room = try RoomId("!remedy:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Remedy")], in: account.key)
        let encrypted = try EventId("$unreadable:fabric.test")
        try await scene.sync([.encrypted(encrypted.rawValue, in: room, at: 1_700_000_200_000)], in: account.key)
        try await scene.select(room, of: account.key)
        try await scene.syncGlobalAccountData(type: "m.direct", content: "{}", in: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let atFirstFrame = composition.window?.timeline.undecryptableRemedies
        let rowAtFirstFrame = composition.window?.timeline.displayed.contains { $0.id == .item(.event(encrypted)) }
        await scene.settle { composition.window?.timeline.undecryptableRemedies != .unknown }
        let followed = composition.window?.timeline.undecryptableRemedies
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(rowAtFirstFrame == true)
        #expect(atFirstFrame == .unknown)
        #expect(followed == UndecryptableRemedies(thisMac: .unknown, keyStorage: false, noKeyStorage: true))
        #expect(end == .quit)
    }

    /// A quit asked for while the app is still launching (Quit from the Dock before the window filled) ends the run once
    /// the first frame is drawn, without starting the runtime: no request leaves and no account is owned.
    @Test func quitDuringLaunchEndsTheRunWithoutStartingTheRuntime() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!quit:fabric.test"), name: "Quit")], in: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        let progress = await composition.quit()
        await scene.runUntilFirstFrame()
        let end = await run.value
        let owned = await composition.process?.runtime.coordinator.runtime(of: account.key)

        // Assert
        #expect(progress == .stopping)
        #expect(end == .quit)
        #expect(scene.milestones.index(of: "runtimeStarted") == nil)
        #expect(scene.serverRequests.isEmpty)
        #expect(owned == nil)
        #expect(composition.phase == .ended)
    }

    /// Whether `content` is a row awaiting decryption.
    static func isAwaitingDecryption(_ content: TimelineItemContent?) -> Bool {
        guard case .awaitingDecryption = content else {
            return false
        }
        return true
    }
}

/// What one launch did by its first frame: the rooms its list showed, the requests that left, the decryption
/// results in the store and the statements it ran on the account store's connections.
struct LaunchWork: Equatable {
    /// Rooms in the list at the first frame.
    let roomsShown: Int
    /// Requests at the wire by the first frame.
    let requests: Int
    /// Decryption results in the store at the first frame.
    let decryptions: Int64
    /// The runs of each statement from the launch to the first frame, by SQL text.
    let runs: [String: Int64]
    /// The SQLite steps of each statement but the spaces rail's (`spacesRail`), by SQL text.
    let steps: [String: Int64]

    /// Launches the app on an account of `count` cached rooms, each with a latest message, and counts its first frame.
    @MainActor
    static func launch(onRooms count: Int) async throws -> LaunchWork {
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let rooms = try (0..<count).map { SceneRoom(room: try RoomId("!work\($0):fabric.test"), name: "Room \($0)") }
        try await scene.join(rooms, in: account.key)
        try await scene.sync(
            rooms.map { .text("$last-\($0.room.rawValue.dropFirst().prefix { $0 != ":" }):fabric.test", in: $0.room, body: "latest message", at: 1_700_000_100_000) },
            in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let statements = scene.statementRunsAtMilestones.statements(at: "firstFrame") ?? [:]
        let work = LaunchWork(
            roomsShown: composition.window?.session?.list.displayed.count ?? 0, requests: scene.requestsAtMilestones.requests(at: "firstFrame") ?? -1,
            decryptions: try await scene.read(account.key) { snapshot throws(StoreFailure) in try snapshot.query(DecryptedEventCount.all, NoBindings()).first ?? -1 },
            runs: statements.mapValues(\.runs), steps: statements.filter { $0.key != spacesRail }.mapValues(\.steps))
        _ = await scene.quit(composition, run: run)
        composition.window?.close()
        return work
    }

    /// The spaces rail's read of the top-level spaces (`TopLevelSpacesQuery`): it reads the room list in order until it
    /// has its page of spaces, so on an account with fewer spaces than a page its steps grow with the rooms.
    static let spacesRail = """
        SELECT r.room_id, e.room_nid
        FROM room_list_entry AS e
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        WHERE s.kind = 2
          AND NOT EXISTS (SELECT 1 FROM space_closure AS c WHERE c.room_nid = e.room_nid AND c.space_nid <> e.room_nid)
        ORDER BY e.sort_key
        LIMIT ?1
        """

    /// The statements a launch runs on the account store before its first frame, with their runs: opening the
    /// store's four readers (their pragmas), nine read transactions (each fenced by the ownership row), the server
    /// facts, the stored stream the freshness board is seeded from (its position and lifecycle, CR-W13-164), the
    /// migration jobs and the newest event; the room list's page, the account's push rules (its rows' Hide Alerts
    /// marks), the account's user tags, the Low Priority section and the server notices section (the rows the sidebar
    /// shows past the page's end while more rows follow it, DESIGN.md 3.4.3) and the spaces rail; the account's activity
    /// line choices (Settings' document with its pending edits, and the conversations that have choices, DESIGN 3.8.8.7),
    /// so the first conversation opens with its hidden lines left out; and per room on the page, point reads for its
    /// summary, latest event, sender and join rule (its row's `number` or `lock`, DESIGN.md 3.4.4).
    @MainActor static let statements: [String: Int64] = {
        let page = Int64(RoomListModel.pageRows)
        return [
            "\nPRAGMA cache_size = -16384;": 4,
            "\nPRAGMA mmap_size = 268435456;": 4,
            "\nPRAGMA temp_store = MEMORY;": 4,
            "PRAGMA foreign_keys = OFF;": 4,
            "PRAGMA query_only = 1;": 4,
            "BEGIN": 9,
            "COMMIT": 9,
            "SELECT o.generation, m.commit_seq FROM ownership AS o, store_meta AS m WHERE o.id = 1 AND m.id = 1": 9,
            "SELECT document FROM server_facts WHERE singleton = 1": 2,
            "SELECT stream_phase, token, continuity_epoch, filter_digest, received_boot, received_ns FROM sync_position WHERE id = 1": 1,
            "SELECT store_id, commit_seq, lifecycle FROM store_meta WHERE id = 1": 1,
            "SELECT job_id, cursor, processed, total FROM migration_job ORDER BY job_id": 1,
            "SELECT event_nid FROM event ORDER BY event_nid DESC LIMIT 1": 1,
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            ORDER BY e.sort_key
            LIMIT ?1
            """: 1,
            spacesRail: 1,
            "SELECT DISTINCT tag_name FROM room_user_tag ORDER BY tag_name": 1,
            // The rooms expected encrypted, once for the page: a clear latest message in one is previewed as not encrypted.
            "SELECT r.room_id FROM room_expected_encryption AS x CROSS JOIN room_ref AS r ON r.room_nid = x.room_nid": 1,
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'05'
            ORDER BY e.sort_key
            LIMIT ?1
            """: 1,
            """
            SELECT r.room_id, e.section, e.sort_key, s.display_name, s.send_queue, s.health,
                   u.unread, u.notify, u.highlight, u.certainty, u.marked_unread, h.kind
            FROM room_list_entry AS e
            JOIN room_ref AS r ON r.room_nid = e.room_nid
            JOIN room_summary AS s ON s.room_nid = e.room_nid
            LEFT JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 1 AND u.root_nid = -1
            LEFT JOIN held_room AS h ON h.room_nid = e.room_nid
            WHERE e.sort_key >= X'04' AND e.sort_key < X'05'
            ORDER BY e.sort_key
            LIMIT ?1
            """: 1,
            "SELECT room_nid FROM room_ref WHERE room_id = ?": 2 * page,
            "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1": 2,
            """
            SELECT p.intent_id, p.patch FROM shared_document_pending AS p JOIN intent AS i ON i.intent_id = p.intent_id
            WHERE p.doc_key = ?1 AND i.state IN (1, 2, 3) ORDER BY i.lane_seq, i.created_commit
            """: 1,
            """
            SELECT DISTINCT p.doc_key FROM shared_document_pending AS p JOIN intent AS i ON i.intent_id = p.intent_id
            WHERE i.state IN (1, 2, 3)
            """: 1,
            "SELECT r.room_id FROM account_data AS a JOIN room_ref AS r ON r.room_nid = a.room_nid WHERE a.scope = 2 AND a.type = ?1": 1,
            """
            SELECT own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage, state_stale_reason,
                   state_coverage_commit, member_coverage, member_coverage_commit, member_partial_reason
            FROM room_meta WHERE room_nid = ?
            """: page,
            """
            SELECT s.validity, s.event_nid, e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
            WHERE s.room_nid = ? AND s.type = ? AND s.state_key = ?
            """: page,
            """
            SELECT room_nid, display_name, name_source, avatar_mxc, kind, directness, encryption, latest_kind,
                   latest_event_nid, latest_txn, preview_text, preview_state, bump_commit, bump_ts, send_queue, tags,
                   predecessor_nid, successor_nid, health
            FROM room_summary WHERE room_nid = ?
            """: page,
            "SELECT event_id FROM event_ref WHERE event_nid = ?": page,
            "SELECT event_nid, room_nid FROM event_ref WHERE event_id = ?": page,
            // The existing latest-event statement returns one more column, the effective edit's refusal flag.
            """
            SELECT e.sender_nid, e.type, json_extract(CAST(e.raw AS TEXT), '$.content.msgtype'),
                   json_extract(CAST(e.raw AS TEXT), '$.content.to'),
                   EXISTS (
                     SELECT 1 FROM event_effective AS f
                     LEFT JOIN decrypted_event AS d ON d.event_nid = f.edit_nid
                     LEFT JOIN inbound_megolm AS m ON m.session_id = d.session_id
                     LEFT JOIN identity_pin AS p ON p.user_nid = m.sender_user_nid
                     WHERE f.event_nid = e.event_nid AND f.edit_nid IS NOT NULL
                       AND (json_extract(CAST(d.sender_evidence AS TEXT), '$.owner') IS NOT NULL
                            OR (m.provenance <> 2 AND p.state = 4)
                            OR (d.event_nid IS NULL AND EXISTS (SELECT 1 FROM undecryptable AS u WHERE u.event_nid = f.edit_nid)))
                   )
            FROM event AS e WHERE e.event_nid = ?1
            """: page,
            "SELECT user_id FROM user_ref WHERE user_nid = ?": page,
        ]
    }()
}

/// The decryption results the store holds.
enum DecryptedEventCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM decrypted_event" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
