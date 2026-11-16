import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Turning encryption on that fails at the server (DC 9.4; the lead's decision of 2026-11-16): the room stays held, so
/// nothing goes in clear while the change has failed; Try Again sends the change again, still held; Keep Unencrypted
/// withdraws the change and releases the hold for what is sent afterwards, while what was held meanwhile stays not sent
/// (`keptUnencrypted`) and goes only if the person sends it again.
@Suite(.scratchDirectory)
struct EncryptionChangeFailedTests {
    /// The server refuses the change: the failed change names the room, the room stays expected encrypted, and a message
    /// queued after the press leaves nothing.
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
        #expect(record.phase == .queued, "it waits behind the failed change")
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
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: held.transaction), lane: .independent)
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

    /// A harness whose server refuses the room's `m.room.encryption` once.
    static func harness() async throws -> SendHarness {
        let harness = try await SendHarness.make(binding: .bound)
        let write = SetRoomStateWithKey(
            roomId: SendHarness.room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), content: try EncryptionTurnedOnHereTests.turnOn().content)
        harness.server.script("PUT \(ScriptedSendServer.path(of: write))", first: [.refused(.forbidden, status: 403)])
        return harness
    }

    /// Room Settings' Turn On.
    static func turnOn(_ harness: SendHarness) async throws {
        try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .serial(.room(SendHarness.room)))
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
