import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `sync.setMarkedUnread` through the production runtime (`ProcessRuntime` over tuwunel; DC 11.5, 12.1; U13): the
/// command the window writes to the account's inbox is imported by the account's owner, which publishes it through
/// `sync.publishMarker` as one `PUT /user/{u}/rooms/{r}/account_data/m.marked_unread`. A second Fabric device of the
/// same user, run by the same runtime, learns the flag only through its own sync. tuwunel's copy, read straight from
/// the server, is the oracle of what was published.
@Suite(.serialized, .scratchDirectory)
struct MarkedUnreadRuntimeTests {
    /// Marking a room unread and then read flips tuwunel's `m.marked_unread` from absent to `{"unread": true}` to
    /// `{"unread": false}`, one request from the first device each, and the second device's store shows each value
    /// once its sync delivered it.
    @Test(.engineGate(.shared))
    func markedUnreadPublishedThroughTheRuntimeFlipsOnServerAndReturnsThroughSync() async throws {
        try await RuntimeScenario.with { scenario in
            // Arrange
            let first = try await scenario.signIn("marker")
            let second = try await scenario.signInAgain(first)
            let room = try await scenario.emojiRoom(as: first)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let marking = try await scenario.owner(of: first, in: runtime)
            let observing = try await scenario.owner(of: second, in: runtime)
            let initial = try await Self.countedFlag(of: room, user: first.user.userID, in: observing, equalTo: nil)
            let serverBefore = try await scenario.markedUnread(of: room, as: first)

            // Act
            _ = try await marking.submitter.submit(try Command(SetMarkedUnreadCommand(room: room, flag: .yes), lane: .independent, origin: .ui))
            try await Self.published(.yes, in: room, user: first.user.userID, by: marking)
            let serverAfterYes = try await scenario.markedUnread(of: room, as: first)
            let seenAfterYes = try await Self.countedFlag(of: room, user: first.user.userID, in: observing, equalTo: Self.flag(of: serverAfterYes))
            _ = try await marking.submitter.submit(try Command(SetMarkedUnreadCommand(room: room, flag: .no), lane: .independent, origin: .ui))
            try await Self.published(.no, in: room, user: first.user.userID, by: marking)
            let serverAfterNo = try await scenario.markedUnread(of: room, as: first)
            let seenAfterNo = try await Self.countedFlag(of: room, user: first.user.userID, in: observing, equalTo: Self.flag(of: serverAfterNo))
            let puts = try await scenario.markedUnreadPuts(of: room, by: first)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(serverBefore == nil)
            #expect(initial == .no)
            #expect(try serverAfterYes.map { try Self.canonical($0) } == "{\"unread\":true}")
            #expect(seenAfterYes == .yes)
            #expect(try serverAfterNo.map { try Self.canonical($0) } == "{\"unread\":false}")
            #expect(seenAfterNo == .no)
            #expect(puts == 2)
        }
    }

    /// The room's `m.marked_unread` flag in `owner`'s store once the store counts the room with the flag `expected`
    /// (`nil` waits only for the room to be counted): read now and after each of the store's commits, with no deadline
    /// (a wait that never ends is the runner watchdog's, which names it). The second device waits for the flag the
    /// server holds, so a wrong publication fails the test at its assertions instead of leaving it waiting.
    private static func countedFlag(of room: RoomId, user: UserId, in owner: AccountRuntime, equalTo expected: MarkedUnread?) async throws
        -> MarkedUnread
    {
        let readers = owner.readers
        let found = await PendingWaits.shared.awaiting("the store counts the room with the marked-unread flag \(String(describing: expected))") {
            () async -> MarkedUnread? in
            await CommitWait.until(feed: owner.feed) { () async -> MarkedUnread? in
                let flag = try? await readers.read { snapshot throws(StoreFailure) -> MarkedUnread? in
                    switch try UnreadRead.counts(of: room, account: user, in: snapshot) {
                    case .counted(let counts): counts.markedUnread
                    case .notCounted: nil
                    }
                }.value
                return expected == nil || flag == expected ? flag : nil
            }
        }
        guard let found else {
            throw MarkedUnreadWaitEnded.beforeFlag
        }
        return found
    }

    /// Returns once `owner`'s store shows `flag` as the room's own marked-unread flag (the command was imported) and
    /// no `sync.publishMarker` intent is live any more, so the `PUT` the command made was answered (or the intent
    /// failed for good): read now and after each of the store's commits, with no deadline.
    private static func published(_ flag: MarkedUnread, in room: RoomId, user: UserId, by owner: AccountRuntime) async throws {
        let readers = owner.readers
        let done = await PendingWaits.shared.awaiting("the marked-unread flag \(flag) imported and published") { () async -> Bool? in
            await CommitWait.until(feed: owner.feed) { () async -> Bool? in
                let settled = try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                    guard case .counted(let counts) = try UnreadRead.counts(of: room, account: user, in: snapshot), counts.markedUnread == flag else {
                        return false
                    }
                    return try snapshot.query(LiveMarkerIntentsProbe.count, NoBindings()).first == 0
                }.value
                return settled == true ? true : nil
            }
        }
        guard done != nil else {
            throw MarkedUnreadWaitEnded.beforePublication
        }
    }

    /// The flag a server document says: `yes` only for `unread: true`, as the counts read it (an absent document is
    /// `no`).
    private static func flag(of document: JSONObject?) -> MarkedUnread {
        document?["unread"] == .bool(true) ? .yes : .no
    }

    /// The canonical text of `object`, so the server's key order never matters.
    private static func canonical(_ object: JSONObject) throws -> String {
        String(decoding: try CanonicalJSON.encode(.object(object)), as: UTF8.self)
    }
}

extension RuntimeScenario {
    /// `device`'s user's `m.marked_unread` document on `room` as tuwunel holds it, read straight from the server; `nil`
    /// when the server has none (404).
    func markedUnread(of room: RoomId, as device: RuntimeDevice) async throws -> JSONObject? {
        let path = GetAccountDataPerRoom(userId: device.user.userID, roomId: room, type: "m.marked_unread").target
        let response = try await server.request(RawAdminRequest(method: .get, path: path), as: device.user)
        guard response.status != 404 else {
            return nil
        }
        return try JSONObject(json: try response.requiring(status: 200..<300, path: path).document().root)
    }

    /// The `PUT`s of `device`'s `m.marked_unread` on `room` that reached the server through the proxy with `device`'s
    /// own access token.
    func markedUnreadPuts(of room: RoomId, by device: RuntimeDevice) async throws -> Int {
        let path = GetAccountDataPerRoom(userId: device.user.userID, roomId: room, type: "m.marked_unread").target.removingPercentEncoding
        return try await proxy.log().filter {
            $0.method == "PUT" && $0.path.removingPercentEncoding == path && $0.accessToken == device.user.accessToken
        }.count
    }
}

/// Why a wait of the marked-unread scenario ended without what it waited for.
private enum MarkedUnreadWaitEnded: Error {
    /// The observing store's commit feed ended (or the wait was cancelled) before it held a new flag.
    case beforeFlag
    /// The marking store's commit feed ended (or the wait was cancelled) before the command was published.
    case beforePublication
}

/// How many `sync.publishMarker` intents are pending, awaiting their observation or parked.
private enum LiveMarkerIntentsProbe: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = 'sync.publishMarker' AND state IN (1, 2, 3)" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
