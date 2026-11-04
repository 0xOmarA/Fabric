import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The state endpoint's answer a send of a room of unknown encryption reads (C86, DC 12.4), on the scripted send server
/// and the harness's manual clock: only the room's `m.room.encryption` state event, or 404, settles the room's
/// encryption; anything else is the server's protocol violation, retried under the send's policy, never recorded and
/// asked again at once.
@Suite(.scratchDirectory)
struct EncryptionStateAnswerTests {
    /// The first backoff of backbone 4.6 with no jitter.
    static let firstBackoff: Duration = .seconds(2)

    /// A server that ignores `format=event` answers the encryption read with the content alone: the send reads once,
    /// waits exactly the first backoff with no other request, then reads again; the 404 it gets then confirms the room
    /// unencrypted and the message goes out once, in clear. Recorded, the content-only answer would leave the encryption
    /// unknown and the send would read again at once, for as long as the server answered that way.
    @Test func encryptionAnswerThatIsNotTheStateEventIsReadAgainOnlyAfterTheBackoff() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!unseen:example.org")
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: SendHarness.me).applyOwnMembership(.joined, room: room, in: &txn)
        }
        let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("hi"))
        let read = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), format: .event)))"
        let put = "PUT \(ScriptedSendServer.path(of: SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: send.transaction, content: SendHarness.content("hi"))))"
        harness.server.script(read, first: [.json(#"{"algorithm":"m.megolm.v1.aes-sha2"}"#)])
        let intent = try await harness.submit(send)

        // Act
        let run = try await harness.launch(watching: [intent])
        let requestsBeforeTheBackoff = harness.server.requests.filter { $0.contains(room.rawValue) }
        let retryDeadline = harness.time.nextDeadline?.after
        await harness.time.advance(by: Self.firstBackoff)
        let outcome = run.outcomes
        await run.stop()
        let encryption = try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: SendHarness.me).encryption(of: room, in: snapshot) }

        // Assert
        #expect(requestsBeforeTheBackoff == [read])
        #expect(retryDeadline == Self.firstBackoff)
        #expect(outcome == [.succeeded])
        #expect(harness.server.requests.filter { $0.contains(room.rawValue) } == [read, read, put])
        guard case .unencrypted(let confirmation) = encryption else {
            Issue.record("the room's encryption is not confirmed: \(encryption)")
            return
        }
        #expect(confirmation.evidence == .stateEndpoint404)
    }
}
