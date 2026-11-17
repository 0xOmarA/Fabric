import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Turning encryption on that fails at the server (DC 9.4; the lead's decision of 2026-11-16): the room stays held, so
/// nothing goes in clear while the change has failed; Try Again sends the change again, still held; Keep Unencrypted
/// withdraws the change and releases the hold for what is sent afterwards, while what was held meanwhile stays not sent
/// (`keptUnencrypted`) and goes only if the person sends it again.
@Suite(.scratchDirectory)
struct EncryptionChangeFailedTests {
    /// The server refuses the change: the failed change is found on its own queue, the room stays expected encrypted,
    /// and a message queued after the press leaves nothing: it waits for the room's encryption, held by the press, not
    /// behind the failed change.
    @Test func aRefusedTurnOnKeepsTheRoomHeldAndIsFound() async throws {
        // Arrange
        let harness = try await Self.harness()
        let message = try SendHarness.text("after turning it on")

        // Act
        try await Self.turnOn(harness)
        try await harness.submit(message)
        try await harness.settle()
        let failure = try await Self.failure(harness)
        let row = try await harness.outgoing(message.transaction)

        // Assert
        #expect(failure != nil, "the failed change is found")
        #expect(try await Self.isHeld(harness))
        #expect(harness.server.puts.isEmpty)
        guard case .found(let record) = row else {
            Issue.record("the message is gone")
            return
        }
        #expect(record.phase == .waiting(.encryptionKnown), "it waits for the room's encryption: \(record.phase)")
    }

    /// Try Again sends the change once more and the room stays held; the failure is no longer shown.
    @Test func tryAgainSendsTheChangeAgainAndTheRoomStaysHeld() async throws {
        // Arrange
        let harness = try await Self.harness()
        try await Self.turnOn(harness)
        try await harness.settle()

        // Act
        try await harness.submit(RetryEncryptionChangeCommand(room: SendHarness.room), lane: .independent)
        try await harness.settle()
        let failure = try await Self.failure(harness)

        // Assert
        #expect(harness.server.stateWrites.map(\.eventType) == ["m.room.encryption"], "the server took only the write Try Again sent")
        #expect(harness.server.requests.filter { $0.hasPrefix("PUT") && $0.contains("/state/m.room.encryption") }.count == 2)
        #expect(failure == nil)
        #expect(try await Self.isHeld(harness))
    }

    /// Two rooms whose changes both failed: Keep Unencrypted in one withdraws only that room's change; the other's is
    /// still found and its room still held. Both changes run on no lane, so the room is told apart by the change itself.
    @Test func keepUnencryptedInOneRoomLeavesAnotherRoomsFailedChange() async throws {
        // Arrange
        let harness = try await Self.harness()
        let other = try RoomId("!other:example.org")
        try Self.refuseTurnOn(in: other, on: harness.server)
        try await Self.turnOn(harness)
        try await harness.settle()
        try await Self.turnOn(harness, in: other)
        try await harness.settle()
        let ownBefore = try await Self.failure(harness)
        let otherBefore = try await harness.read { snapshot throws(StoreFailure) in try FailedEncryptionChange.failure(in: other, in: snapshot) }

        // Act
        try await harness.submit(KeepUnencryptedCommand(room: SendHarness.room), lane: .independent)
        try await harness.settle()
        let otherFailure = try await harness.read { snapshot throws(StoreFailure) in try FailedEncryptionChange.failure(in: other, in: snapshot) }
        let failure = try await Self.failure(harness)
        let held = try await Self.isHeld(harness)

        // Assert
        #expect(ownBefore != nil && otherBefore != nil && ownBefore != otherBefore, "each room finds its own change")
        #expect(otherFailure == otherBefore, "the other room's failed change is still there")
        #expect(failure == nil)
        #expect(!held)
    }

    /// Keep Unencrypted: the failed change is withdrawn, the hold released; the message held meanwhile ends not sent as
    /// `keptUnencrypted` and leaves nothing. A message written afterwards keeps its place behind it, as behind any message
    /// not sent (C54), and leaves nothing either until the person sends the held one (its Send, after the question): then
    /// both go out, in order, unencrypted.
    @Test func keepUnencryptedReleasesTheHoldOnlyForWhatIsSentAfterwards() async throws {
        // Arrange
        let harness = try await Self.harness()
        let held = try SendHarness.text("held while it failed")
        let later = try SendHarness.text("sent after keeping it unencrypted")
        try await Self.turnOn(harness)
        try await harness.submit(held)
        try await harness.settle()

        // Act
        try await harness.submit(KeepUnencryptedCommand(room: SendHarness.room), lane: .independent)
        try await harness.settle()
        let heldRow = try await harness.outgoing(held.transaction)
        let failure = try await Self.failure(harness)
        let stillHeld = try await Self.isHeld(harness)
        try await harness.submit(later)
        try await harness.settle()
        let putsAfterLater = harness.server.puts.map(\.transaction)
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: held.transaction, unencrypted: true), lane: .independent)
        try await harness.settle()

        // Assert
        #expect(failure == nil)
        #expect(!stillHeld)
        guard case .found(let record) = heldRow else {
            Issue.record("the held message is gone")
            return
        }
        #expect(record.phase == .failed(.keptUnencrypted))
        #expect(putsAfterLater.isEmpty, "nothing left before the person sent the held message")
        #expect(harness.server.puts.map(\.transaction) == [held.transaction, later.transaction], "both left, in order, once the held one was sent")
        #expect(harness.server.puts.allSatisfy { $0.eventType == "m.room.message" })
    }

    /// A message written after Keep Unencrypted waits behind the held one (C54): its row says it waits behind a message not
    /// sent (`behindNotSent`), never "Sending…", and once the held one is sent both go, in order.
    @Test func aMessageWrittenAfterKeepUnencryptedSaysWhyItWaits() async throws {
        // Arrange
        let harness = try await Self.harness()
        let held = try SendHarness.text("held while it failed")
        let later = try SendHarness.text("written after keeping it unencrypted")
        try await Self.turnOn(harness)
        try await harness.submit(held)
        try await harness.settle()
        try await harness.submit(KeepUnencryptedCommand(room: SendHarness.room), lane: .independent)
        try await harness.settle()

        // Act
        try await harness.submit(later)
        try await harness.settle()
        let waiting = try await harness.repository.items(in: SendHarness.room).first { $0.transaction == later.transaction }
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: held.transaction, unencrypted: true), lane: .independent)
        try await harness.settle()
        let afterSend = try await harness.repository.items(in: SendHarness.room).first { $0.transaction == later.transaction }

        // Assert
        #expect(waiting?.queue == .behindNotSent, "the later message says why it waits: \(String(describing: waiting?.queue))")
        #expect(afterSend?.queue != .behindNotSent)
        #expect(harness.server.puts.map(\.transaction) == [held.transaction, later.transaction])
    }

    /// A call's invite on its own lane, queued before the press while the room was unencrypted, whose `PUT` is on its way
    /// when the person keeps the room unencrypted: Keep Unencrypted must not end it, since it may already have reached the
    /// server (its request left this Mac); it goes on and is recorded sent.
    @Test func aSendWhoseRequestIsOnItsWayIsNotEndedByKeepUnencrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let invite = SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), lane: .call(try CallID("call-1")), eventType: try EventType("m.call.invite"),
            content: JSONObject(members: [JSONObject.Member(key: "call_id", value: "call-1"), JSONObject.Member(key: "version", value: "1")]),
            kind: .callSignal)
        harness.server.hold(invite.transaction)
        try await harness.submit(invite)
        let run = try await harness.launch()
        let held = await harness.server.awaitHeld(1, settling: harness.time)
        try await Self.turnOn(harness)
        try await run.settle()

        // Act
        try await harness.submit(KeepUnencryptedCommand(room: SendHarness.room), lane: .independent)
        try await run.settle()
        let afterKeep = try await harness.outgoing(invite.transaction)
        harness.server.release()
        try await run.settle()
        await run.stop()
        let ended = try await harness.outgoing(invite.transaction)

        // Assert
        #expect(held == .reached)
        if case .found(let record) = afterKeep {
            #expect(record.phase != .failed(.keptUnencrypted), "a send that may have left was declared not sent")
        }
        #expect(harness.server.puts.filter { $0.transaction == invite.transaction }.count == 1)
        if case .found(let record) = ended {
            #expect(record.phase == .sent(try EventId("$\(invite.transaction.rawValue)")))
        }
    }

    /// A file uploaded in clear before the press (the room was unencrypted then), whose message the press then held: the
    /// change runs at once and fails, and the message waits as long as an encrypted send waits for its server, then ends
    /// not sent. Keep Unencrypted marks it `keptUnencrypted`; the server holds the one file uploaded before the press and
    /// no event. Sent again, the room still unencrypted, the message goes out once with that same file: nothing is
    /// uploaded twice (the lead's decision of 2026-11-17: the first upload is reused only while the room stays
    /// unencrypted).
    @Test func aFileUploadedBeforeThePressStaysTheOnlyUploadAndGoesOnlyWhenSent() async throws {
        // Arrange
        let harness = try await Self.harness()
        let file = try SendLimitFailureTests.stage(Data("uploaded before the press".utf8), into: harness.staging)
        let media = try SendLimitFailureTests.media(file)
        harness.server.holdUploads()
        try await harness.submit(media)
        let run = try await harness.launch()
        let uploading = await harness.server.awaitHeld(1, settling: harness.time)
        try await Self.turnOn(harness)
        harness.server.release()
        try await run.settle()
        var waited = Duration.zero
        while waited <= ShareBounds.answerBound + SendReadiness.prerequisiteBound {
            await harness.time.advance(by: SendReadiness.prerequisiteBound)
            waited += SendReadiness.prerequisiteBound
            try await run.settle()
        }
        let putsWhileHeld = harness.server.puts.count

        // Act
        try await harness.submit(KeepUnencryptedCommand(room: SendHarness.room), lane: .independent)
        try await run.settle()
        let kept = try await harness.outgoing(media.transaction)
        let intentsAtKeep = try await harness.intents()
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: media.transaction, unencrypted: true), lane: .independent)
        try await run.settle()
        await run.stop()

        // Assert
        #expect(uploading == .reached)
        #expect(putsWhileHeld == 0)
        guard case .found(let record) = kept else {
            Issue.record("the message is gone")
            return
        }
        #expect(record.phase == .failed(.keptUnencrypted), "\(record.phase); \(intentsAtKeep)")
        #expect(harness.server.uploads.count == 1, "nothing was uploaded again")
        #expect(harness.server.puts.filter { $0.transaction == media.transaction }.count == 1)
        #expect(try MediaIdExpiryTests.sentURL(in: harness) == harness.server.uploads.first?.uri.rawValue)
    }

    /// A harness whose server refuses the room's `m.room.encryption` once, for a reason other than the right (a refusal
    /// for want of the right ends the hold instead, `EncryptionChangeNotBehindSendsTests`).
    static func harness() async throws -> SendHarness {
        let harness = try await SendHarness.make(binding: .bound)
        try refuseTurnOn(in: SendHarness.room, on: harness.server)
        return harness
    }

    /// Scripts `server` to refuse `room`'s `m.room.encryption` once, as a malformed request.
    static func refuseTurnOn(in room: RoomId, on server: ScriptedSendServer) throws {
        let write = SetRoomStateWithKey(
            roomId: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), content: try EncryptionTurnedOnHereTests.turnOn().content)
        server.script("PUT \(ScriptedSendServer.path(of: write))", first: [.refused(.badJson, status: 400)])
    }

    /// Room Settings' Turn On in `room`, on no lane as the window submits it.
    static func turnOn(_ harness: SendHarness, in room: RoomId = SendHarness.room) async throws {
        let command = try EncryptionTurnedOnHereTests.turnOn()
        try await harness.submit(SetStateCommand(room: room, eventType: command.eventType, stateKey: command.stateKey, content: command.content), lane: .independent)
    }

    /// The failed change of the harness's room.
    static func failure(_ harness: SendHarness) async throws -> IntentID? {
        try await harness.read { snapshot throws(StoreFailure) in try FailedEncryptionChange.failure(in: SendHarness.room, in: snapshot) }
    }

    /// Whether the harness's room is expected encrypted.
    static func isHeld(_ harness: SendHarness) async throws -> Bool {
        try await harness.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(SendHarness.room) else {
                return false
            }
            return try ExpectedEncryption.isExpected(nid, in: snapshot)
        }
    }
}
