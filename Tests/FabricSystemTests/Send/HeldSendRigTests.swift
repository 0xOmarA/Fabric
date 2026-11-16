import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// A message Alice's production app host made with no network path, watched by Bob, the room's other member, on the
/// rig's `MemoryHomeserver` (DESIGN 3.12.3): after an hour without a connection it is held, so Bob receives nothing when
/// the path returns; Send Now delivers it to him exactly once, and Delete leaves him nothing. The host's clocks are the
/// rig's manual clocks, so the hour passes with no wall-clock wait.
@Suite(.scratchDirectory)
struct HeldSendRigTests {
    /// Offline for an hour, then online: Bob reads nothing; after Send Now he reads the message once, and nothing sends
    /// it again in the minute after (longer than any retry pause of a room send).
    @Test func bobReceivesAHeldMessageOnlyThroughSendNowAndOnce() async throws {
        try await SendRig.with(named: "held-send-now") { rig in
            // Arrange
            let (bob, room) = try await Self.roomWithBob(rig)
            let transaction = try TransactionId("held-send-now")
            try await Self.sendOffline("written offline", transaction: transaction, in: room, rig: rig)

            // Act
            try await rig.rig.time.advance(by: .seconds(3_600))
            try await rig.settle()
            try await rig.app.command("path", ["interface": "en0"])
            try await rig.settle()
            let whileHeld = try await Self.bodies(in: room, as: bob, rig: rig)
            try await rig.submit(raw: RetryOutgoingCommand(room: room, item: transaction), room: room)
            try await rig.settle()
            // Past the room send's longest retry pause (60 s), so a second send would have gone by now.
            try await rig.rig.time.advance(by: .seconds(61))
            try await rig.settle()
            let afterSendNow = try await Self.bodies(in: room, as: bob, rig: rig)

            // Assert
            #expect(whileHeld.isEmpty)
            #expect(afterSendNow == ["written offline"])
            #expect(rig.puts(in: room).count == 1)
        }
    }

    /// Offline for 59 minutes 59 seconds, then online: the message goes by itself, and Bob reads it once.
    @Test func bobReceivesAMessageThatWaitedLessThanAnHour() async throws {
        try await SendRig.with(named: "held-short") { rig in
            // Arrange
            let (bob, room) = try await Self.roomWithBob(rig)
            try await Self.sendOffline("just in time", transaction: try TransactionId("held-short"), in: room, rig: rig)

            // Act
            try await rig.rig.time.advance(by: .seconds(3_599))
            try await rig.settle()
            try await rig.app.command("path", ["interface": "en0"])
            try await rig.settle()
            let received = try await Self.bodies(in: room, as: bob, rig: rig)

            // Assert
            #expect(received == ["just in time"])
        }
    }

    /// Offline for an hour, Delete, then online: Bob reads nothing, and the server received no request of it.
    @Test func bobReceivesNothingOfAHeldMessageDeleted() async throws {
        try await SendRig.with(named: "held-delete") { rig in
            // Arrange
            let (bob, room) = try await Self.roomWithBob(rig)
            let transaction = try TransactionId("held-delete")
            try await Self.sendOffline("never meant", transaction: transaction, in: room, rig: rig)
            try await rig.rig.time.advance(by: .seconds(3_600))
            try await rig.settle()

            // Act
            try await rig.submit(raw: CancelOutgoingCommand(room: room, item: transaction), room: room)
            try await rig.settle()
            try await rig.app.command("path", ["interface": "en0"])
            try await rig.settle()
            try await rig.rig.time.advance(by: .seconds(61))
            try await rig.settle()
            let received = try await Self.bodies(in: room, as: bob, rig: rig)

            // Assert
            #expect(received.isEmpty)
            #expect(rig.puts(in: room).isEmpty)
        }
    }

    /// Bob creates an unencrypted room, invites Alice, and her host joins it.
    private static func roomWithBob(_ rig: SendRig) async throws -> (ModelAccount, RoomId) {
        let bob = try rig.model.registerUser("bob")
        let created = try await rig.call(.post, "createRoom", body: ["invite": [.string(rig.alice.user.userId.rawValue)]], as: bob)
        let room = try RoomId(try #require(created.field("room_id")?.textValue))
        try await rig.settle()
        try await rig.membership("join", in: room)
        try await rig.settle()
        return (bob, room)
    }

    /// Takes Alice's host offline and submits `body` into `room` as the window does.
    private static func sendOffline(_ body: String, transaction: TransactionId, in room: RoomId, rig: SendRig) async throws {
        try await rig.app.command("path", [:])
        try await rig.settle()
        try await rig.submit(["send": ["room": .string(room.rawValue), "body": .string(body), "transaction": .string(transaction.rawValue)]])
        try await rig.settle()
    }

    /// The bodies of the text messages Bob reads in `room`, oldest first.
    private static func bodies(in room: RoomId, as bob: ModelAccount, rig: SendRig) async throws -> [String] {
        let answer = try await rig.call(
            .get, "rooms/\(RigPath.segment(room.rawValue))/messages", query: [QueryItem(name: "dir", value: "b"), QueryItem(name: "limit", value: "100")],
            body: nil, as: bob)
        guard case .object(let page) = answer, case .array(let chunk)? = page["chunk"] else {
            return []
        }
        return chunk.reversed().compactMap { event in
            guard case .object(let fields) = event, fields["type"] == "m.room.message", case .object(let content)? = fields["content"],
                case .string(let body)? = content["body"]
            else {
                return nil
            }
            return body
        }
    }
}
