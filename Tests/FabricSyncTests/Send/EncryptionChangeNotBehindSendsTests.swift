import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The change turning a room's encryption on runs the moment it is pressed, never behind the room's messages (DC 9.4;
/// the lead's decision of 2026-11-17). Until then it waited on the room's lane: a message whose file went up before the
/// press, and whose event the last check refused once the press held the room, waited for the change, which waited for
/// the message; the message ended "not sent" and the change never ran. A change the server refuses for want of the right
/// ends the hold, and the room's messages go as they would have.
@Suite(.scratchDirectory)
struct EncryptionChangeNotBehindSendsTests {
    /// The press lands while a message's file is on its way up, unencrypted, in a room still unencrypted. The change runs
    /// at once; once its echo arrives, the message is planned encrypted and its file goes up again as ciphertext.
    @Test func aFileOnItsWayAtThePressDoesNotKeepTheChangeWaiting() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        let plaintext = Data("uploaded while the room was unencrypted".utf8)
        let media = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(plaintext, into: harness.staging))
        harness.server.holdUploads()
        try await harness.submit(media)
        let run = try await harness.launch()
        let uploading = await harness.server.awaitHeld(1, settling: harness.time)

        // Act
        try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .independent)
        harness.server.release()
        try await run.settle()
        let changesWritten = harness.server.stateWrites.map(\.eventType)
        try await harness.join(SendHarness.room, state: try UnreadFixture.baseState(of: SendHarness.room) + [try EncryptionTurnedOnHereTests.echo(of: 1)])
        try await run.settle()
        await run.stop()

        // Assert
        #expect(uploading == .reached)
        #expect(changesWritten == ["m.room.encryption"], "the change ran while the message waited")
        #expect(harness.server.puts.isEmpty, "nothing was sent in clear")
        #expect(harness.server.uploads.count == 2, "the file went up again")
        #expect(harness.server.uploads.dropFirst().allSatisfy { $0.bytes != Array(plaintext) }, "the second upload is ciphertext")
        #expect(try await EncryptedCreationOrderTests.isPlannedEncrypted(harness), "the message is planned encrypted")
    }

    /// The server refuses the change for want of the right: the hold ends, and a message queued after the press goes as it
    /// would have in the unencrypted room.
    @Test func aChangeRefusedForWantOfTheRightEndsTheHold() async throws {
        // Arrange
        let harness = try await Self.refusing(.forbidden, status: 403)
        let message = try SendHarness.text("after a refused turn on")

        // Act
        try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .independent)
        try await harness.submit(message)
        try await harness.settle()
        let held = try await Self.isHeld(harness)

        // Assert
        #expect(!held)
        #expect(harness.server.puts.map(\.transaction) == [message.transaction])
        #expect(harness.server.puts.map(\.eventType) == ["m.room.message"])
    }

    /// A change refused for another reason leaves the room held: nothing goes in clear.
    @Test func aChangeRefusedForAnotherReasonKeepsTheHold() async throws {
        // Arrange
        let harness = try await Self.refusing(.badJson, status: 400)
        let message = try SendHarness.text("after a failed turn on")

        // Act
        try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .independent)
        try await harness.submit(message)
        try await harness.settle()
        let held = try await Self.isHeld(harness)

        // Assert
        #expect(held)
        #expect(harness.server.puts.isEmpty)
    }

    /// A harness whose server refuses the room's `m.room.encryption` once with `kind` at `status`.
    static func refusing(_ kind: MatrixErrorKind, status: Int) async throws -> SendHarness {
        let harness = try await SendHarness.make(binding: .bound)
        let write = SetRoomStateWithKey(
            roomId: SendHarness.room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), content: try EncryptionTurnedOnHereTests.turnOn().content)
        harness.server.script("PUT \(ScriptedSendServer.path(of: write))", first: [.refused(kind, status: status)])
        return harness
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
