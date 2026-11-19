import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The read-marker line and who has seen a message through the app's production composition against tuwunel (spec
/// `read_markers.md`, `receipts.md`; PN 5.1, ES 3.2; CR-W14-37): the timeline and its Seen by read are built over the
/// `AccountSurface` the window opens, and the other side of the room is another client talking to the
/// server directly, so what the models show reached the app only through its `/sync`.
///
/// Nothing waits on a clock: each wait is for the account's next commit (`CommitWait`) or the model's next frame
/// request. A model is built once the store holds what it should show, so its first read already sees it and a model
/// that shows something else fails the assertion instead of waiting.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReadMarkerCapabilityTests {
    /// Bob posts three messages; another device of the account moves only `m.fully_read` to the second (no receipt).
    /// A timeline opened after the app synced the marker places its New line where it did before: where the sidebar's
    /// count says the unread messages start, which the marker does not move (the lead's decision for the owner's report
    /// R10, over `read_markers.md`'s marker-first rule; the marker is still written with the receipt for other clients).
    @Test func fullyReadSetByAnotherDeviceLeavesTheLineWhereTheCountPutsIt() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await otherDevice.join(room)
            _ = try await bob.send("one", in: room)
            let second = try await bob.send("two", in: room)
            let third = try await bob.send("three", in: room)
            try await Self.untilStored(surface, "the third message") { snapshot throws(StoreFailure) in
                (try snapshot.query(PlacedEventProbe.byID, third.rawValue).first ?? 0) > 0 ? true : nil
            }
            let before = await Self.lineOfNewTimeline(over: surface, room: room, showing: third)

            // Act
            try await otherDevice.setFullyRead(second, in: room)
            try await Self.untilStored(surface, "the fully-read marker") { snapshot throws(StoreFailure) in
                try snapshot.query(ResolvedFullyReadProbe.ofRoom, room.rawValue).first == second.rawValue ? true : nil
            }
            let after = await Self.lineOfNewTimeline(over: surface, room: room, showing: third)

            // Assert
            #expect(after == before)
            #expect(after != second)
        }
    }

    /// Another device of the account moved `m.fully_read` to Bob's third message, and the app synced it. A fully-read
    /// command for the first message, as a relaunched window's gate submits it for the rows it shows (its in-memory
    /// marker positions start empty), is imported without desiring anything: no fully-read marker reaches the outbox,
    /// the stored marker stays at the third message and so does the server's, read back by the other device (U10,
    /// PN 1.11.3).
    ///
    /// The import is known to have happened once a read receipt submitted after the command is desired: the importer
    /// takes the inbox in submission order, and the receipt's outbox row stays. (The command's `imported_command`
    /// tombstone does not: the next import call prunes it once the inbox row is gone, so a wait for it could miss it
    /// and never end.)
    @Test func fullyReadBehindAnotherDevicesMarkerIsNeverDesired() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await otherDevice.join(room)
            let first = try await bob.send("one", in: room)
            _ = try await bob.send("two", in: room)
            let third = try await bob.send("three", in: room)
            try await otherDevice.setFullyRead(third, in: room)
            try await Self.untilStored(surface, "the other device's marker") { snapshot throws(StoreFailure) in
                try snapshot.query(ResolvedFullyReadProbe.ofRoom, room.rawValue).first == third.rawValue ? true : nil
            }
            let behind = try Command(SetFullyReadCommand(room: room, event: first), lane: .independent, origin: .ui)
            let later = try Command(
                MarkReadCommand(
                    room: room, event: third, thread: .main, receipt: Self.notificationActionReceipt,
                    evidence: ReadEvidence(userAction: .notificationAction)),
                lane: .independent, origin: .ui)

            // Act
            _ = try await surface.commands.submit(behind)
            _ = try await surface.commands.submit(later)
            try await Self.untilStored(surface, "the later receipt's outbox row") { snapshot throws(StoreFailure) in
                (try snapshot.query(OutboxRowsProbe.ofKind, Parameters(room.rawValue, OwnMarkerKind.readPrivate)).first ?? 0) > 0 ? true : nil
            }
            let desired = try await surface.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(OutboxRowsProbe.ofKind, Parameters(room.rawValue, OwnMarkerKind.fullyRead)).first ?? 0
            }.value
            let stored = try await surface.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(ResolvedFullyReadProbe.ofRoom, room.rawValue).first
            }.value
            let served = try await otherDevice.fullyRead(in: room)

            // Assert
            #expect(desired == 0)
            #expect(stored == third.rawValue)
            #expect(served == third)
        }
    }

    /// The app's fully-read marker, its main-timeline receipt and its thread receipt reach the server as sent: once all
    /// three are acknowledged, another device of the user reads `m.fully_read` at the target, the main receipt with
    /// `thread_id` `main` and the thread receipt with the root's ID (read_markers.yaml, receipts.yaml; PN 1.11.3 Threads
    /// row). Both receipt types the app sends are shown: the private one every notification's Mark as Read sends (the
    /// type `ReceiptKindRule` gives a switch the notification's process cannot read), and the public one of a
    /// conversation whose Send Read Receipts is on; before 2026-11-16 only a public receipt, which the notification
    /// action never sends, was tried on a real server. Only the receipts at the two events the app marked are compared:
    /// tuwunel also keeps an unthreaded private receipt of its own for the account, at an event the app never marked. A
    /// marker the server refuses fails its intent, which ends the wait
    /// too, so it fails the assertions instead of leaving the test waiting.
    @Test(arguments: [Self.notificationActionReceipt, ReceiptKindRule.kind(conversation: .on, account: nil)])
    func ownMarkersReachTheServerWithTheirFieldsAndThreads(_ receipt: OwnReceiptKind) async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await otherDevice.join(room)
            let root = try await bob.send("root", in: room)
            let reply = try await bob.sendThreadReply("in the thread", root: root, in: room)
            let main = try await bob.send("after the thread", in: room)
            try await Self.untilStored(surface, "Bob's messages") { snapshot throws(StoreFailure) in
                let placedMain = try snapshot.query(PlacedEventProbe.byID, main.rawValue).first ?? 0
                let placedReply = try snapshot.query(PlacedEventProbe.byID, reply.rawValue).first ?? 0
                return placedMain > 0 && placedReply > 0 ? true : nil
            }
            let commands = [
                try Command(SetFullyReadCommand(room: room, event: main), lane: .independent, origin: .ui),
                try Command(
                    MarkReadCommand(room: room, event: main, thread: .main, receipt: receipt, evidence: ReadEvidence(userAction: .notificationAction)),
                    lane: .independent, origin: .ui),
                try Command(
                    MarkReadCommand(
                        room: room, event: reply, thread: .thread(root: root), receipt: receipt, evidence: ReadEvidence(userAction: .notificationAction)),
                    lane: .independent, origin: .ui),
            ]

            // Act
            for command in commands {
                _ = try await surface.commands.submit(command)
            }
            try await Self.untilStored(surface, "the three acknowledgements or a refused marker") { snapshot throws(StoreFailure) in
                let acknowledged = try snapshot.query(AcknowledgedOutboxProbe.ofRoom, room.rawValue).first ?? 0
                let failed = try snapshot.query(FailedMarkerIntentsProbe.count, NoBindings()).first ?? 0
                return acknowledged == 3 || failed > 0 ? true : nil
            }
            let acknowledged = try await surface.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(AcknowledgedOutboxProbe.ofRoom, room.rawValue).first ?? 0
            }.value
            let fullyRead = try await otherDevice.fullyRead(in: room)
            let receipts = try await otherDevice.ownReadReceipts(in: room, type: receipt == .read ? "m.read" : "m.read.private")
                .filter { [main, reply].contains($0.key) }

            // Assert
            #expect(acknowledged == 3)
            #expect(fullyRead == main)
            #expect(receipts == [main: .named("main"), reply: .named(root.rawValue)])
        }
    }

    /// The type of every receipt a notification's Mark as Read sends, by the app's rule (`NotificationResponseRouter`).
    nonisolated static let notificationActionReceipt = ReceiptKindRule.kind(conversation: .unreadable, account: nil)

    /// The account sends a message (from another of its devices) and Bob posts an `m.read` receipt on it: the Seen by
    /// read of a timeline built over the production surface lists Bob, and listed nobody before the receipt.
    @Test func seenByListsOtherUsersReceiptOnTheOwnMessage() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await otherDevice.join(room)
            let own = try await otherDevice.send("hello", in: room)
            try await Self.untilStored(surface, "the own message") { snapshot throws(StoreFailure) in
                (try snapshot.query(PlacedEventProbe.byID, own.rawValue).first ?? 0) > 0 ? true : nil
            }
            let before = await Self.seenByOfNewTimeline(over: surface, room: room, event: own)

            // Act
            try await bob.postReadReceipt(own, in: room)
            try await Self.untilStored(surface, "Bob's receipt") { snapshot throws(StoreFailure) in
                try snapshot.query(PlacedReadReceiptProbe.ofUser, bob.account.userID.rawValue).first == own.rawValue ? true : nil
            }
            let after = await Self.seenByOfNewTimeline(over: surface, room: room, event: own)

            // Assert
            #expect(before == [])
            #expect(after == [bob.account.userID])
        }
    }

    /// Returns once `read` finds a value in `surface`'s store, read now and after each of its commits.
    private static func untilStored(
        _ surface: AccountSurface, _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool?
    ) async throws {
        let readers = surface.readers
        guard await CommitWait.until(feed: surface.feed, { () async -> Bool? in try? await readers.read(read).value }) != nil else {
            throw CapabilityWaitError.stoppedWaiting(what)
        }
    }

    /// The event before the read-marker line of a timeline of `room` opened now over `surface`, once it shows `event`.
    private static func lineOfNewTimeline(over surface: AccountSurface, room: RoomId, showing event: EventId) async -> EventId? {
        let frames = SurfaceFrames()
        let timeline = TimelineModel(context: context(of: surface, frames: frames), room: room, thread: .main)
        await frames.run { events(in: timeline).contains(event) }
        return eventBeforeLine(timeline)
    }

    /// Who a timeline of `room`'s main timeline built now over `surface` says has seen `event`, as its More actions menu
    /// reads it on opening; nil when it cannot say.
    private static func seenByOfNewTimeline(over surface: AccountSurface, room: RoomId, event: EventId) async -> [UserId]? {
        let timeline = TimelineModel(context: context(of: surface, frames: SurfaceFrames()), room: room, thread: .main)
        guard case .readers(let readers) = await timeline.readers(of: event) else {
            return nil
        }
        return readers.map(\.reader.user)
    }

    /// The timeline context the window builds for `surface` (`AccountSession.context(for:capabilities:)`), with frames
    /// from `frames`.
    private static func context(of surface: AccountSurface, frames: SurfaceFrames) -> TimelineContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimelineContext(
            account: surface.key, ownUser: surface.account.userId, ownDevice: surface.account.deviceId, reader: surface.readers, feed: surface.feed,
            scheduler: frames, pagination: surface.pagination, events: surface.events, retryClock: surface.time.continuous, echoes: surface.echoes, freshness: FreshnessBoard(),
            warm: WarmTimelines(),
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
    }

    /// The events of the timeline's rows, in order.
    private static func events(in timeline: TimelineModel) -> [EventId] {
        timeline.rows.compactMap(\.shownEvent)
    }

    /// The event of the last event row before the read-marker line, if the timeline shows the line.
    private static func eventBeforeLine(_ timeline: TimelineModel) -> EventId? {
        var last: EventId?
        for row in timeline.rows {
            if row.id == .readMarker {
                return last
            }
            if let event = row.shownEvent {
                last = event
            }
        }
        return nil
    }
}

/// Why a capability test stopped waiting.
enum CapabilityWaitError: Error {
    /// The wait ended (its task cancelled or the feed closed) before it found what it waited for.
    case stoppedWaiting(String)
}

/// How many timeline items place an event, by event ID.
private enum PlacedEventProbe: StoreQuery {
    /// By event ID.
    case byID

    /// The event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT count(*) FROM timeline_item AS t JOIN event_ref AS e ON e.event_nid = t.event_nid WHERE e.event_id = ?1 AND t.kind = 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The event a room's stored `m.fully_read` names, once it is placed.
private enum ResolvedFullyReadProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id FROM fully_read AS f JOIN room_ref AS r ON r.room_nid = f.room_nid JOIN event_ref AS e ON e.event_nid = f.event_nid
        WHERE r.room_id = ?1 AND f.resolved_key IS NOT NULL
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The events a user's placed `m.read` receipts name.
private enum PlacedReadReceiptProbe: StoreQuery {
    /// By user ID.
    case ofUser

    /// The user ID.
    typealias Bindings = String
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id FROM receipt AS c JOIN user_ref AS u ON u.user_nid = c.user_nid JOIN event_ref AS e ON e.event_nid = c.event_nid
        WHERE u.user_id = ?1 AND c.receipt_type = 1 AND c.resolved_key IS NOT NULL
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// How many own markers or receipts of one kind a room ever desired (`receipt_outbox` rows).
private enum OutboxRowsProbe: StoreQuery {
    /// By room ID and marker kind.
    case ofKind

    /// The room ID and the kind.
    typealias Bindings = Parameters<String, OwnMarkerKind>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT count(*) FROM receipt_outbox AS o JOIN room_ref AS r ON r.room_nid = o.room_nid WHERE r.room_id = ?1 AND o.kind = ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// How many own markers and receipts of a room the server acknowledged at their desired position.
private enum AcknowledgedOutboxProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM receipt_outbox AS o JOIN room_ref AS r ON r.room_nid = o.room_nid
        WHERE r.room_id = ?1 AND o.sent_key IS NOT NULL AND o.sent_key = o.desired_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// How many `sync.publishMarker` intents failed for good.
private enum FailedMarkerIntentsProbe: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = 'sync.publishMarker' AND state = 5" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// A frame scheduler the test drives: frames run as the models ask for them, only while the test waits.
@MainActor
final class SurfaceFrames: FrameScheduling {
    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0
    /// The test waiting for a request.
    private var waiter: CheckedContinuation<Void, Never>?

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame and wakes the waiting test.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        waiter?.resume()
        waiter = nil
    }

    /// Runs frames as clients ask for them until `done` holds after a frame, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if pending.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { waiter = $0 }
                } onCancel: {
                    Task { @MainActor in self.wake() }
                }
            }
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
