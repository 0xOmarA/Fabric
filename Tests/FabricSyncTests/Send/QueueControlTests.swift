import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Editing, cancelling and redacting queued items (DC 12.7): the dividing line is whether request bytes are frozen,
/// read inside the import transaction, never what a process remembers (attack R2-INTEGRITY-09).
@Suite(.scratchDirectory)
struct QueueControlTests {
    /// A cancel of an item with no frozen bytes deletes its intent and its row; nothing is ever sent.
    @Test func cancelOfQueuedItemDeletesIntentAndRow() async throws {
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("never mind")
        try await harness.submit(send)

        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: send.transaction))
        let row = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        #expect(row == .noRow)
        #expect(intents.isEmpty)
        #expect(harness.server.puts.isEmpty)
    }

    /// Redacting an item that has no frozen bytes cancels it instead: no redaction intent is created and the item's
    /// row is gone.
    @Test func redactOfQueuedItemCancelsWithoutRedaction() async throws {
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("oops")
        try await harness.submit(send)

        try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(send.transaction), reason: .none, transaction: .generate()))
        let row = try await harness.outgoing(send.transaction)
        let intents = try await harness.intents()

        #expect(row == .noRow)
        #expect(intents.isEmpty)
    }

    /// An edit of an item with no frozen bytes rewrites its content in place: no `m.replace` intent exists, and the one
    /// request, sent once the engine runs, carries the edited text.
    @Test func editBeforeTheBytesFreezeSendsOnlyTheEditedContentOnce() async throws {
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("first draft")
        let intent = try await harness.submit(send)

        try await harness.submit(EditOutgoingCommand(room: SendHarness.room, item: send.transaction, content: SendHarness.content("final"), replacement: .generate()))
        let edited = try await harness.content(send.transaction)
        let intents = try await harness.intents()
        let outcome = try await harness.settle(intent)

        #expect(edited == SendHarness.content("final"))
        #expect(intents == ["sync.sendRoomEvent:1"])
        #expect(outcome == .succeeded)
        #expect(harness.server.puts.map(\.transaction) == [send.transaction])
        #expect(harness.server.puts.map(\.body) == [SendHarness.content("final").jsonValue().encoded()])
    }

    @Test func correctingAQueuedThreadReplyPreservesItsPlacementAndOriginalTransaction() async throws {
        let harness = try await SendHarness.make()
        let root = try EventId("$thread")
        let reply = try EventId("$earlier")
        let relation = MessagePlacement.reply(to: reply, .thread(root: root)).relation(fallback: .root)
        let original = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: relation.applied(to: SendHarness.content("south")), target: relation.target, thread: relation.sendThread)
        let intent = try await harness.submit(original)
        let corrected: JSONObject = [
            "msgtype": "m.text", "body": "north", "format": "org.matrix.custom.html", "formatted_body": "<strong>north</strong>",
            "m.mentions": ["user_ids": ["@al:example.org"]],
        ]
        let edit = SendRoomEventCommand(
            room: original.room, transaction: .generate(), eventType: original.eventType,
            content: ["msgtype": "m.text", "body": "* north", "m.new_content": .object(corrected), "m.relates_to": ["rel_type": "m.replace"]],
            kind: .edit, target: .pending(original.transaction))
        try await harness.submit(edit)
        let expected = relation.applied(to: corrected)
        #expect(try await harness.content(original.transaction) == expected)
        #expect(try await harness.outgoing(edit.transaction) == .noRow)
        #expect(try await harness.settle(intent) == .succeeded)
        #expect(harness.server.puts.map(\.transaction) == [original.transaction])
        let sent = try #require(harness.server.puts.first)
        #expect(try JSONDocument.parse(sent.body).root.value() == .object(expected))
    }

    @Test func aComposerCorrectionDuringTransmissionIsOneFormattedReplacement() async throws {
        let harness = try await SendHarness.make()
        let original = try SendHarness.text("south")
        harness.server.hold()
        let intent = try await harness.submit(original)
        let run = try await harness.launch(watching: [intent])
        try #require(await harness.server.awaitHeld(1, settling: harness.time) == .reached)
        let edit = SendRoomEventCommand(
            room: original.room, transaction: .generate(), eventType: original.eventType,
            content: [
                "msgtype": "m.text", "body": "* north", "format": "org.matrix.custom.html", "formatted_body": "* <strong>north</strong>",
                "m.new_content": ["msgtype": "m.text", "body": "north", "format": "org.matrix.custom.html", "formatted_body": "<strong>north</strong>"],
                "m.relates_to": ["rel_type": "m.replace"], "m.mentions": [:],
            ], kind: .edit, target: .pending(original.transaction))
        try await harness.submit(edit)
        func latest() async throws -> LatestSelection {
            try await harness.read { snapshot throws(StoreFailure) in
                try LatestEvent.select(room: SendHarness.room, ownUser: SendHarness.me, plaintext: TestPlaintexts(), words: SummaryFixture.words, in: snapshot)
            }
        }
        let queued = try await latest()
        harness.server.release()
        try await run.settle()
        await run.stop()
        let bodies = try harness.server.puts.map { try JSONDocument.parse($0.body).root.value() }
        #expect(queued.latest == .outgoing(original.transaction))
        #expect(queued.preview == .text(UserText("north")))
        #expect(try await latest() == queued)
        var expected = edit.content
        expected["m.relates_to"] = ["rel_type": "m.replace", "event_id": .string("$\(original.transaction.rawValue)")]
        #expect(harness.server.puts.map(\.transaction) == [original.transaction, edit.transaction])
        #expect(bodies == [.object(original.content), .object(expected)])
    }

    /// An edit of an item whose bytes are frozen (its `PUT` is in flight) leaves those bytes alone and queues an
    /// `m.replace` that waits for the original; the replacement names the original's event once it is known. Exactly two
    /// `PUT`s go out and no intent is left.
    @Test func editWhileThePutIsInFlightSendsAReplacementNamingTheOriginal() async throws {
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("frozen")
        let replacement = TransactionId.generate()
        harness.server.hold()
        let intent = try await harness.submit(send)

        let run = try await harness.launch(watching: [intent])
        try #require(await harness.server.awaitHeld(1, settling: harness.time) == .reached)
        try await harness.submit(EditOutgoingCommand(room: SendHarness.room, item: send.transaction, content: SendHarness.content("edited"), replacement: replacement))
        harness.server.release()
        try await run.settle()
        let outcomes = run.outcomes
        await run.stop()
        let bodies = try harness.server.puts.map { try JSONDocument.parse($0.body).root.value() }
        let intents = try await harness.intents()

        #expect(outcomes == [.succeeded])
        #expect(harness.server.puts.map(\.transaction) == [send.transaction, replacement])
        #expect(bodies.first == .object(SendHarness.content("frozen")))
        #expect(bodies.last == ["msgtype": "m.text", "body": "* edited", "m.new_content": .object(SendHarness.content("edited")),
            "m.relates_to": ["rel_type": "m.replace", "event_id": .string("$\(send.transaction.rawValue)")]])
        #expect(intents.isEmpty)
    }

    /// A message the server refused for good fails at the head of the room's queue and the message behind it is not
    /// sent; dismissing the refused one (its bytes were frozen, but the refusal delivered nothing) deletes its intent and
    /// row, and the message behind it is then sent.
    @Test func cancellingARefusedHeadRemovesItAndSendsTheMessageBehind() async throws {
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)
        let refused = try SendHarness.text("refused")
        let behind = try SendHarness.text("behind")
        let refusedIntent = try await harness.submit(refused)
        let blocked = try await harness.settle(refusedIntent)
        // An edit already recorded by the composer may import after the refusal.
        let edit = SendRoomEventCommand(
            room: refused.room, transaction: .generate(), eventType: refused.eventType,
            content: ["msgtype": "m.text", "body": "* correction", "m.new_content": .object(SendHarness.content("correction")),
                "m.relates_to": ["rel_type": "m.replace"]], kind: .edit, target: .pending(refused.transaction))
        try await harness.submit(edit)
        let behindIntent = try await harness.submit(behind)
        #expect(try await harness.settle(behindIntent) == nil)
        let putsWhileBlocked = harness.server.puts.map(\.transaction)

        try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: refused.transaction))
        let row = try await harness.outgoing(refused.transaction)
        #expect(try await harness.outgoing(edit.transaction) == .noRow)
        let unblocked = try await harness.settle(behindIntent)

        #expect(blocked == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(putsWhileBlocked == [refused.transaction])
        #expect(row == .noRow)
        #expect(unblocked == .succeeded)
        #expect(harness.server.puts.map(\.transaction) == [refused.transaction, behind.transaction])
    }

    /// Redacting a sent item queues `sync.redact` on the room's lane for the event the server returned, with the
    /// redaction's own row; nothing is sent before the engine runs it.
    @Test func redactingASentItemQueuesOneRedactionOfItsServerEvent() async throws {
        let harness = try await SendHarness.make()
        let send = try SendHarness.text("sent")
        let sent = try await harness.settle(try await harness.submit(send))
        let redaction = TransactionId.generate()

        try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(send.transaction), reason: .stated("typo"), transaction: redaction))
        let row = try await harness.outgoing(redaction)
        let intents = try await harness.intents()

        #expect(sent == .succeeded)
        guard case .found(let record) = row else {
            Issue.record("the redaction has no row")
            return
        }
        #expect(record.kind == .redaction)
        #expect(record.target == .event(try EventId("$\(send.transaction.rawValue)")))
        #expect(intents == ["sync.redact:1"])
        #expect(harness.server.redactions.isEmpty)
    }

    /// The queued redaction of a sent item goes out as one `PUT /rooms/{room}/redact/{event}/{txnId}` under the
    /// redaction's own transaction ID with the stated reason; its row shows it sent with the server's event ID until
    /// sync places the redaction.
    @Test func redactionOfASentItemGoesOutOnceUnderItsOwnTransaction() async throws {
        let harness = try await SendHarness.make()
        let target = try await Self.sentItem(in: harness)
        let redaction = TransactionId.generate()
        let intent = try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(target), reason: .stated("typo"), transaction: redaction))

        let outcome = try await harness.settle(intent)
        let row = try await harness.outgoing(redaction)
        let intents = try await harness.intents()

        #expect(outcome == .succeeded)
        #expect(harness.server.redactions == [ServedRedaction(event: try EventId("$\(target.rawValue)"), transaction: redaction, reason: "typo")])
        guard case .found(let record) = row else {
            Issue.record("the redaction's row is gone")
            return
        }
        #expect(record.phase == .sent(try EventId("$redaction-\(redaction.rawValue)")))
        #expect(intents.isEmpty)
    }

    /// A redaction whose response was lost is sent again under the same transaction ID, so the server deduplicates it
    /// (backbone 4.5), after exactly the first backoff of backbone 4.6 (2 s with no jitter): a nanosecond before it only
    /// the lost request exists, at it the second goes out, the two are identical, and the row shows the redaction sent.
    @Test func lostRedactionIsResentUnderItsTransactionAfterExactlyTheBackoff() async throws {
        let harness = try await SendHarness.make()
        let target = try await Self.sentItem(in: harness)
        let redaction = TransactionId.generate()
        harness.server.loseRedactionResponses(1)
        let intent = try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(target), reason: .stated("typo"), transaction: redaction))
        let event = try EventId("$\(target.rawValue)")
        let request = "PUT \(ScriptedSendServer.path(of: RedactEvent(roomId: SendHarness.room, eventId: event, txnId: redaction)))"

        let run = try await harness.launch(watching: [intent])
        try #require(await harness.server.awaitRequest(request, settling: harness.time) == .reached)
        let firstDeadline = harness.time.nextDeadline?.after
        await harness.time.advance(by: Self.firstBackoff - .nanoseconds(1))
        let beforeTheBackoff = harness.server.redactions.count
        let outcomesBefore = run.outcomes
        await harness.time.advance(by: .nanoseconds(1))
        let outcomesAfter = run.outcomes
        await run.stop()
        let row = try await harness.outgoing(redaction)

        let sent = ServedRedaction(event: event, transaction: redaction, reason: "typo")
        #expect(firstDeadline == Self.firstBackoff)
        #expect(beforeTheBackoff == 1)
        #expect(outcomesBefore == [nil])
        #expect(outcomesAfter == [.succeeded])
        #expect(harness.server.redactions == [sent, sent])
        #expect(harness.server.requests.filter { $0 == request }.count == 2)
        guard case .found(let record) = row else {
            Issue.record("the redaction's row is gone")
            return
        }
        #expect(record.phase == .sent(try EventId("$redaction-\(redaction.rawValue)")))
    }

    /// A redaction event sync stored before the `PUT` answered (without a transaction ID to match it by) is found when
    /// the response is recorded: the redaction's row stays until then, and goes in that transaction instead of showing
    /// the redaction sent.
    @Test func redactionSyncedBeforeItsResponseIsDeletedWhenTheResponseIsRecorded() async throws {
        let harness = try await SendHarness.make()
        let target = try await Self.sentItem(in: harness)
        let redaction = TransactionId.generate()
        let intent = try await harness.submit(RedactCommand(room: SendHarness.room, target: .pending(target), reason: .stated("typo"), transaction: redaction))
        let synced = UnreadEvent(
            id: try EventId("$redaction-\(redaction.rawValue)"), sender: SendHarness.me, type: "m.room.redaction", stateKey: nil,
            content: #"{"redacts":"$\#(target.rawValue)","reason":"typo"}"#)
        try await harness.sync([synced], edges: try UnreadEdges.first())
        let before = try await harness.outgoing(redaction)

        let outcome = try await harness.settle(intent)
        let after = try await harness.outgoing(redaction)

        guard case .found = before else {
            Issue.record("sync reconciled the redaction's row without its transaction ID")
            return
        }
        #expect(outcome == .succeeded)
        #expect(harness.server.redactions.map(\.transaction) == [redaction])
        #expect(after == .noRow)
    }

    /// The first retry delay of backbone 4.6 with no jitter: 1 s × 2^1.
    private static let firstBackoff: Duration = .seconds(2)

    /// Sends one text and runs the engine until it has nothing left to do; returns its transaction ID once the server
    /// answered it.
    private static func sentItem(in harness: SendHarness) async throws -> TransactionId {
        let send = try SendHarness.text("sent")
        let outcome = try await harness.settle(try await harness.submit(send))
        try #require(outcome == .succeeded)
        return send.transaction
    }
}
