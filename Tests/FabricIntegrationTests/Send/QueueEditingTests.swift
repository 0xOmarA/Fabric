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
    /// BB-A31: the proxy forwards the message and drops every response, and no sync runs to bring its echo back, so
    /// the original stays at `transmit`, its bytes frozen and its outcome unknown, through the move to a new owner;
    /// the user edits it there, and the edit is imported before any retry or sync can learn the outcome. The server then holds the original once and an
    /// `m.replace` with the edit, which nio reads as the original's new text. A message edited while it waits
    /// offline is sent once with the edited text and no `m.replace`. The first owner's `PUT` is awaited as it comes back
    /// to the recorder and the proxy's log entry for it as finished, and the server is read once for the dropped event.
    @Test
    func editAfterFrozenBytesBecomesReplacement() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            let lostResponses = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .dropAfterForward)
            let frozen = try SendRoomEventCommand.text("original", in: room)
            let offline = try SendRoomEventCommand.text("typed offline", in: room)
            let lane = Lane.serial(.room(room))

            // Act
            let dropped = try await first.running(sync: .off) { _ in
                try await first.submit(frozen)
                try await first.untilPuts(atLeast: 1, sending: frozen.transaction, "the frozen send's PUT comes back")
                return try await fixture.net.proxy.finishedLog { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") }
            }
            let reachedServer = try await fixture.sent("m.room.message", in: room)
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            let replacement = TransactionId.generate()
            try await second.submit(EditOutgoingCommand(room: room, item: frozen.transaction, content: Self.text("edited after freeze"), replacement: replacement), lane: lane)
            let originalAtEdit = try await Self.intentHeader(of: frozen.transaction, owner: second)
            try await fixture.net.proxy.removeRule(lostResponses)
            try await second.running { _ in
                try await second.waitForSent(replacement, "the replacement is recorded")
            }
            setup.conditions.set(.unsatisfied)
            let unchanged = TransactionId.generate()
            try await second.running(sync: .off) { _ in
                try await second.submit(offline)
                try await second.submit(EditOutgoingCommand(room: room, item: offline.transaction, content: Self.text("edited offline"), replacement: unchanged), lane: lane)
            }
            setup.conditions.set(.satisfied)
            try await second.running { _ in
                try await second.waitForSent(offline.transaction, "the offline message is recorded")
            }
            await second.release()
            let history = try await fixture.sent("m.room.message", in: room)
            try await bob.syncOnce()
            let edits = try await Self.edits(seenBy: bob, in: room)
            await bob.stop()

            // Assert
            #expect(dropped.count == 1)
            #expect(reachedServer.map(\.body) == ["original"])
            #expect(originalAtEdit?.step == SendRoomEventStep.transmit.rawValue)
            #expect(originalAtEdit?.state == .pending)
            #expect(history.map(\.body) == ["original", "* edited after freeze", "edited offline"])
            #expect(history.map(\.transaction) == [frozen.transaction.rawValue, replacement.rawValue, offline.transaction.rawValue])
            try #require(history.count == 3)
            #expect(Self.relation(of: history[1]) == ["m.replace", history[0].id])
            #expect(Self.newBody(of: history[1]) == "edited after freeze")
            #expect(Self.relation(of: history[2]).isEmpty)
            #expect(edits == [NioEdit(target: history[0].id, newBody: "edited after freeze")])
        }
    }

    /// The user redacts a message Fabric sent: `sync.redact` issues one `PUT /rooms/{room}/redact/{event}/{txnId}`
    /// under the redaction's transaction ID with the reason, sync brings the redaction back and reconciles its row,
    /// and tuwunel serves Alice's only message with its content stripped and her redaction with the reason. The
    /// engines run with sync off: once the redaction's row shows it sent, one sync pass (`SendRun.syncPass(_:)`)
    /// brings it back, so a row sync never reconciles fails the wait for the row's end at idle.
    @Test
    func redactionOfSentMessageRedactsItOnTheServer() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let send = try SendRoomEventCommand.text("regrettable", in: room)
            let redaction = TransactionId.generate()
            try await fixture.net.proxy.resetCounters()

            // Act
            try await owner.running(sync: .off) { run in
                try await owner.submit(send)
                try await owner.waitForSent(send.transaction, "the message is recorded")
                try await owner.submit(
                    RedactCommand(room: room, target: .pending(send.transaction), reason: .stated("typo"), transaction: redaction), lane: .serial(.room(room)))
                try await owner.waitForSent(redaction, "the redaction is answered")
                try await run.syncPass("sync brings the redaction")
                try await owner.waitForArrival(redaction, "the redaction is reconciled") { $0 == nil }
            }
            await owner.release()
            let history = try await fixture.history(of: room)
            let redactions = try await fixture.net.proxy.log().filter { $0.method == "PUT" && $0.path.contains("/redact/") }

            // Assert
            let messages = history.filter { $0.type == "m.room.message" && $0.sender == fixture.alice }
            #expect(messages.count == 1)
            let original = try #require(messages.first)
            let redactionEvent = try #require(history.first { $0.type == "m.room.redaction" && $0.sender == fixture.alice })
            #expect(original.content == .object(JSONObject()))
            #expect(Self.member("reason", of: redactionEvent) == "typo")
            #expect(redactions.map(\.status) == [200])
            #expect(redactions.map(\.path).allSatisfy { $0.hasSuffix("/\(redaction.rawValue)") })
        }
    }

    /// The member `key` of an event's content.
    private static func member(_ key: JSONKey, of event: ServerEvent) -> JSONValue? {
        guard case .object(let content) = event.content else {
            return nil
        }
        return content[key]
    }

    /// The intent row behind `transaction`'s outgoing item, as the store holds it now.
    private static func intentHeader(of transaction: TransactionId, owner: SendOwner) async throws -> IntentHeader? {
        guard case .found(let record) = try await owner.outgoing(transaction), case .found(let header) = try await owner.intent(record.intent) else {
            return nil
        }
        return header
    }

    /// The replacements nio pages back in `room`, read as a client renders them: the event each one replaces and
    /// the body of its `m.new_content`, never the `* ` fallback.
    private static func edits(seenBy peer: NioPeer, in room: RoomId) async throws -> [NioEdit] {
        let page = try await peer.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 100])
        return try page.member("events").elements().compactMap { event in
            guard let content = event["source"]?["content"], let relation = content["m.relates_to"],
                try relation.decodeIfPresent(String.self, at: "rel_type") == "m.replace"
            else {
                return nil
            }
            return NioEdit(target: try relation.decode(String.self, at: "event_id"), newBody: try content["m.new_content"]?.decodeIfPresent(String.self, at: "body"))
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

/// One replacement nio read: the event it replaces and its new body.
private struct NioEdit: Equatable {
    /// The replaced event's ID.
    let target: String
    /// The body of `m.new_content`, when it has one.
    let newBody: String?
}
