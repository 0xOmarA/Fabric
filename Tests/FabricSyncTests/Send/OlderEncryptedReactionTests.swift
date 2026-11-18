import FabricAPI
import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A reaction an older build sent encrypted (before 2026-11-17; the owner's report R19), taken back after the update:
/// nothing on the wire can change what that event is. The removal still goes out, exactly one redaction of that
/// `m.room.encrypted` event with no reason and nothing else, and other clients still draw what is left as a deleted
/// message (DC 9.4's first named exception says so).
@Suite(.scratchDirectory)
struct OlderEncryptedReactionTests {
    /// The account's own encrypted annotation of a message, its relation in clear as the specification keeps it, taken
    /// back: one redaction of it, no reason, no event sent.
    @Test func takingBackAReactionSentEncryptedBeforeTheUpdateRedactsThatEventAndNothingElse() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let target = try EventId("$theirs:example.org")
        let old = try EventId("$old-reaction:example.org")
        let encrypted = UnreadEvent(
            id: old, sender: SendHarness.me, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEhAA","session_id":"older","m.relates_to":{"rel_type":"m.annotation","event_id":"$theirs:example.org","key":"👍"}}"#)
        try await harness.sync([.message(target.rawValue), encrypted], edges: try UnreadEdges.first())
        let removal = RedactCommand(room: SendHarness.room, target: .event(old), reason: .none, transaction: .generate())

        // Act
        let outcome = try await harness.settle(try await harness.submit(removal))

        // Assert
        #expect(outcome == .succeeded)
        #expect(harness.server.redactions == [ServedRedaction(event: old, transaction: removal.transaction, reason: nil)])
        #expect(harness.server.puts.isEmpty)
    }
}
