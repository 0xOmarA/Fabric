import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `ClearSendGuard` (DC 12.4): whatever planned them, bytes in clear never reach the network for a room that is
/// encrypted or expected encrypted. Each test breaks the caller on purpose: it hands `transmit` an `m.room.message`
/// frozen in clear, as a wrong gate or a room that turned encrypted after the freeze would, and the step answers
/// `clearRefused` without a request; its recording plans the item again from its prerequisites. A room confirmed
/// unencrypted still gets its plaintext.
@Suite(.scratchDirectory)
struct ClearSendGuardTests {
    /// The room the tests send into.
    static let room = try! RoomId("!guarded:example.org")

    /// A room seen encrypted: the frozen plaintext is refused and nothing is sent; the recording goes back to the
    /// prerequisites.
    @Test func plaintextFrozenForAnEncryptedRoomNeverLeaves() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.join(Self.room, state: try EncryptedCreationOrderTests.created(of: Self.room))
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))
        let payload = try Self.frozenInClear(in: Self.room)

        // Act
        let response = try await kind.runRemote(.transmit, payload, trace: TraceID.random())
        let recorded = try await harness.write { txn throws(StoreFailure) in try kind.record(.transmit, response, payload, in: &txn) }

        // Assert
        #expect(harness.server.puts.isEmpty)
        guard case .clearRefused = response else {
            Issue.record("the plaintext was not refused: \(response)")
            return
        }
        guard case .next(.awaitPrerequisites, let next) = recorded else {
            Issue.record("the refused item was not planned again: \(recorded)")
            return
        }
        #expect(next.stage == .fresh)
    }

    /// A room the account created encrypted whose encryption event no sync has shown yet (its state reads unknown): the
    /// frozen plaintext is refused all the same.
    @Test func plaintextFrozenForARoomExpectedEncryptedNeverLeaves() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.join(Self.room, state: try EncryptedCreationOrderTests.midCreation(of: Self.room))
        try await harness.write { txn throws(StoreFailure) in
            try ExpectedEncryption.expect(Self.room, nid: try txn.intern(Self.room), source: .createdWithInitialState, invitees: [], in: &txn)
        }
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))

        // Act
        let response = try await kind.runRemote(.transmit, try Self.frozenInClear(in: Self.room), trace: TraceID.random())

        // Assert
        #expect(harness.server.puts.isEmpty)
        guard case .clearRefused = response else {
            Issue.record("the plaintext was not refused: \(response)")
            return
        }
    }

    /// A room confirmed unencrypted by a complete snapshot (the harness's own room): the plaintext goes out once.
    @Test func plaintextForARoomConfirmedUnencryptedLeaves() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let kind = SendRoomEventKind(context: harness.context, creator: IntentCreator(kinds: harness.kinds))

        // Act
        let response = try await kind.runRemote(.transmit, try Self.frozenInClear(in: SendHarness.room), trace: TraceID.random())

        // Assert
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
        guard case .sent = response else {
            Issue.record("the plaintext into an unencrypted room did not leave: \(response)")
            return
        }
    }

    /// An `m.room.message` committed in clear for `room`, ready for `transmit`.
    static func frozenInClear(in room: RoomId) throws -> SendRoomEventPayload {
        let text =
            #"{"room":"\#(room.rawValue)","lane":"room","txn":"fabG","type":"m.room.message","target":{"target":"none"},"media":{"none":true},"stage":{"stage":"frozen","frozen":{"type":"m.room.message","content":{"msgtype":"m.text","body":"in clear"}}}}"#
        return try SendRoomEventPayload(json: try JSONDocument.parse(Array(text.utf8)).root)
    }
}
