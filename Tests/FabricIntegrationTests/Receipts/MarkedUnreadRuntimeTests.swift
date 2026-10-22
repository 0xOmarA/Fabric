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
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func markedUnreadPublishedThroughTheRuntimeFlipsOnServerAndReturnsThroughSync() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let first = try await scenario.signIn("marker")
            let second = try await scenario.signInAgain(first)
            let room = try await scenario.emojiRoom(as: first)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let marking = try await scenario.owner(of: first, in: runtime)
            let observing = try await scenario.owner(of: second, in: runtime)
            let initial = try await Self.countedFlag(of: room, user: first.user.userID, in: observing.readers, otherThan: nil)
            let serverBefore = try await scenario.markedUnread(of: room, as: first)

            // Act
            _ = try await marking.submitter.submit(try Command(SetMarkedUnreadCommand(room: room, flag: .yes), lane: .independent, origin: .ui))
            let serverAfterYes = try await scenario.markedUnread(of: room, as: first, otherThan: serverBefore)
            let seenAfterYes = try await Self.countedFlag(of: room, user: first.user.userID, in: observing.readers, otherThan: initial)
            _ = try await marking.submitter.submit(try Command(SetMarkedUnreadCommand(room: room, flag: .no), lane: .independent, origin: .ui))
            let serverAfterNo = try await scenario.markedUnread(of: room, as: first, otherThan: serverAfterYes)
            let seenAfterNo = try await Self.countedFlag(of: room, user: first.user.userID, in: observing.readers, otherThan: seenAfterYes)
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

    /// The room's `m.marked_unread` flag in `readers`' store once the store counts the room and the flag differs from
    /// `previous` (`nil` waits only for the room to be counted).
    private static func countedFlag(of room: RoomId, user: UserId, in readers: ReaderPool, otherThan previous: MarkedUnread?) async throws
        -> MarkedUnread
    {
        try await eventuallyFinds("the store counts the room with a new marked-unread flag", timeout: .seconds(90), interval: .milliseconds(50)) {
            let flag = try await readers.read { snapshot throws(StoreFailure) -> MarkedUnread? in
                switch try UnreadRead.counts(of: room, account: user, in: snapshot) {
                case .counted(let counts): counts.markedUnread
                case .notCounted: nil
                }
            }.value
            return flag == previous ? nil : flag
        }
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
        let response = try await instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
        guard response.status != 404 else {
            return nil
        }
        return try JSONObject(json: try response.requiring(status: 200..<300, path: path).document().root)
    }

    /// The document of `markedUnread(of:as:)` once it differs from `previous`.
    func markedUnread(of room: RoomId, as device: RuntimeDevice, otherThan previous: JSONObject?) async throws -> JSONObject? {
        try await eventuallyFinds("tuwunel's m.marked_unread changes", timeout: .seconds(90), interval: .milliseconds(50)) {
            let current = try await markedUnread(of: room, as: device)
            return current == previous ? nil : .some(current)
        }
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
