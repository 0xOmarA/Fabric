import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Editing queued items against tuwunel through the fault proxy, with a nio peer reading the room (DC 12.7,
/// backbone 4.4, attack R2-INTEGRITY-09): the dividing line is whether request bytes were committed, never what a
/// process remembers.
@Suite(.scratchDirectory)
struct QueueEditingTests {
    /// BB-A31: the proxy forwards a message and drops the response; ownership moves to a new owner; the user edits the
    /// message, whose bytes count as possibly delivered: the server holds the original once and an `m.replace` with
    /// the edit, which nio reads. A message edited while it waits offline is sent once with the edited text and no
    /// `m.replace`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func editAfterFrozenBytesBecomesReplacement() async throws {
        try await EngineFixture.with(suite: "w71-a31") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .dropAfterForward, times: 1)
            let frozen = try SendRoomEventCommand.text("original", in: room)
            let offline = try SendRoomEventCommand.text("typed offline", in: room)
            let lane = Lane.serial(.room(room))

            // Act
            try await first.running { _ in
                try await first.submit(frozen)
                try await eventually("the dropped PUT reached the server", timeout: .seconds(30)) {
                    try await fixture.sent("m.room.message", in: room).count == 1
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            let replacement = TransactionId.generate()
            try await second.running { _ in
                try await second.submit(EditOutgoingCommand(room: room, item: frozen.transaction, content: Self.text("edited after freeze"), replacement: replacement), lane: lane)
                try await second.waitForPhase(replacement, "the replacement is recorded") { isSent($0) || $0 == nil }
            }
            setup.conditions.set(.unsatisfied)
            let unchanged = TransactionId.generate()
            try await second.running(sync: .off) { _ in
                try await second.submit(offline)
                try await second.submit(EditOutgoingCommand(room: room, item: offline.transaction, content: Self.text("edited offline"), replacement: unchanged), lane: lane)
            }
            setup.conditions.set(.satisfied)
            try await second.running { _ in
                try await second.waitForPhase(offline.transaction, "the offline message is recorded") { isSent($0) || $0 == nil }
            }
            await second.release()
            let history = try await fixture.sent("m.room.message", in: room)
            try await bob.syncOnce()
            let seen = try await bob.messages(in: room).map(\.body)
            await bob.stop()

            // Assert
            #expect(history.map(\.body) == ["original", "* edited after freeze", "edited offline"])
            #expect(history.map(\.transaction) == [frozen.transaction.rawValue, replacement.rawValue, offline.transaction.rawValue])
            #expect(Self.relation(of: history[1]) == ["m.replace", history[0].id])
            #expect(Self.newBody(of: history[1]) == "edited after freeze")
            #expect(Self.relation(of: history[2]).isEmpty)
            #expect(seen.contains("* edited after freeze"))
        }
    }

    /// A text content.
    private static func text(_ body: String) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))])
    }

    /// The `rel_type` and `event_id` of an event's relation, empty when it has none.
    private static func relation(of event: ServerEvent) -> [String] {
        guard case .object(let content) = event.content, case .object(let relation) = content["m.relates_to"],
            case .string(let type) = relation["rel_type"], case .string(let target) = relation["event_id"]
        else {
            return []
        }
        return [type, target]
    }

    /// The body of an event's `m.new_content`.
    private static func newBody(of event: ServerEvent) -> String? {
        guard case .object(let content) = event.content, case .object(let new) = content["m.new_content"], case .string(let body) = new["body"] else {
            return nil
        }
        return body
    }
}
