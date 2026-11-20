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

/// Typing and presence through the app's production composition against tuwunel (spec `typing_notifications.md`,
/// `presence.md`; DC 6.4, 12.1; ES 3.1 `presence.yaml`; CR-W6-13, CR-W6-17): the models and reads come from the
/// `AccountSurface` the window opens, and the other side is another client talking to the server directly.
///
/// Nothing waits on a clock. A typing change is known to have reached the app once two messages Bob sends after it are
/// stored one after the other: the second one's response came from a request issued after the first one's response
/// was finished, typing and presence included, so the account's map is read only once it must hold the change.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EphemeralCapabilityTests {
    /// Bob starts typing in a room the account shares with him: a typing model built over the surface lists Bob. Bob
    /// stops: a model built afterwards lists nobody.
    @Test func otherUsersTypingReachesTheRoomsTypingModel() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await ServerSide(scenario.user, at: scenario.server.serverURL).join(room)
            try await Self.barrier(bob, in: room, surface: surface)
            let before = await Self.typingOfNewModel(over: surface, room: room)

            // Act
            try await bob.setTyping(true, in: room)
            try await Self.barrier(bob, in: room, surface: surface)
            let typing = await Self.typingOfNewModel(over: surface, room: room)
            try await bob.setTyping(false, in: room)
            try await Self.barrier(bob, in: room, surface: surface)
            let stopped = await Self.typingOfNewModel(over: surface, room: room)

            // Assert
            #expect(before == [])
            #expect(typing == [bob.account.userID])
            #expect(stopped == [])
        }
    }

    /// Bob sets his presence and a status message. With presence stripped from every `/sync` answer since the test
    /// began, the surface's on-demand read (`GET /presence/{userId}/status`) is the only way it can reach the app, and
    /// the account's map then holds both.
    @Test func otherUsersPresenceAndStatusReachTheAppOnDemand() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            _ = try await scenario.proxy.addRule(
                ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: "/_matrix/client/v3/sync") + "$"), .rewrite([.delete(path: "presence")]))
            let bob = ServerSide(try await scenario.server.registerUser(prefix: "bob"), at: scenario.server.serverURL)
            let room = try await bob.createRoom(inviting: [scenario.user.userID])
            try await ServerSide(scenario.user, at: scenario.server.serverURL).join(room)
            try await Self.barrier(bob, in: room, surface: surface)
            try await bob.setPresence("unavailable", status: "In a meeting")
            let synced = surface.ephemeral.snapshot().presence[bob.account.userID]
            let mark = try await scenario.proxy.logMark()

            // Act
            let outcome = await surface.presence.refresh(bob.account.userID)
            let report = surface.ephemeral.snapshot().presence[bob.account.userID]
            let reads = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/presence/") && $0.path.hasSuffix("/status") }

            // Assert
            #expect(synced?.statusMessage == nil)
            #expect(outcome == .read(.merged))
            #expect(report?.state == "unavailable")
            #expect(report?.statusMessage == "In a meeting")
            #expect(reads.map(\.method) == ["GET"])
        }
    }

    /// The user chooses "away" with the status message "In a meeting" through the surface's commands: once the choice is
    /// acknowledged, another device of the user reads both back from the server.
    @Test func ownStatusMessageIsPublishedAndReadBack() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let choice = SetPresenceCommand(presence: .unavailable, status: .message(try PresenceStatusText("In a meeting")))
            try await scenario.proxy.captureWire()
            let mark = try await scenario.proxy.logMark()

            // Act
            _ = try await surface.commands.submit(try Command(choice, lane: .independent, origin: .ui))
            let readers = surface.readers
            let acknowledged = await CommitWait.until(feed: surface.feed) { () async -> Bool? in
                let flag = try? await readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(AcknowledgedPresenceProbe.current, NoBindings()).first
                }.value
                return flag == 1 ? true : nil
            }
            let served = try await otherDevice.presence(of: scenario.user.userID)
            let published = try await scenario.proxy.wire(since: mark).filter { $0.method == "PUT" && $0.path.contains("/presence/") }
                .map { "\($0.index): \(String(decoding: $0.body, as: UTF8.self))" }
            let exchanges = try await scenario.proxy.log().filter { $0.path.hasSuffix("/sync") || $0.path.contains("/presence/") }
                .map { entry in
                    let phase = entry.index < mark ? "before command mark" : "from command mark"
                    let status = entry.status.map(String.init) ?? "none"
                    let choice = entry.query["set_presence"] ?? ""
                    return "\(entry.index) \(phase): \(entry.method) \(choice), \(entry.progress), HTTP \(status), start \(entry.wallStarted ?? 0), duration \(entry.wallSeconds ?? 0)"
                }

            // Assert
            #expect(acknowledged == true)
            #expect(
                served == ServedPresence(state: "unavailable", status: "In a meeting"),
                "Presence PUT bodies: \(published). Presence and sync exchanges: \(exchanges)")
        }
    }

    /// Bob sends two messages, each once the app stored the one before: every typing or presence change made before
    /// the call is in the account's map when it returns.
    private static func barrier(_ bob: ServerSide, in room: RoomId, surface: AccountSurface) async throws {
        for step in ["first", "second"] {
            let event = try await bob.send("barrier \(step)", in: room)
            let readers = surface.readers
            let stored = await CommitWait.until(feed: surface.feed) { () async -> Bool? in
                let count = try? await readers.read { snapshot throws(StoreFailure) in try snapshot.query(StoredEventProbe.byID, event.rawValue).first }
                    .value
                return (count ?? 0) > 0 ? true : nil
            }
            guard stored != nil else {
                throw CapabilityWaitError.stoppedWaiting("the \(step) barrier message")
            }
        }
    }

    /// The users the first read of a typing model of `room` built now over `surface` lists.
    private static func typingOfNewModel(over surface: AccountSurface, room: RoomId) async -> [UserId] {
        let model = TypingModel(source: surface.ephemeral, room: room, account: surface.account.userId, readers: surface.readers, feed: surface.feed)
        await model.applied(atLeast: 1)
        return model.typing.map(\.user)
    }
}

/// How many timeline items place an event, by event ID.
private enum StoredEventProbe: StoreQuery {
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

/// Whether the server acknowledged the newest presence choice: 1 when it did.
private enum AcknowledgedPresenceProbe: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// 1 or 0.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT sent_revision IS NOT NULL AND sent_revision = revision FROM presence_outbox WHERE id = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
