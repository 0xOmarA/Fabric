import FabricCore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The presence events of `/sync` responses reach the engine's in-memory latest-value map (DC 6.4 "Ephemeral",
/// `presence.md`): `EphemeralState.snapshot().presence` holds each user's newest report, as the server sent it.
@Suite(.scratchDirectory)
struct EphemeralPresenceTests {
    /// Alice's report in the second response replaces her first one whole (her `currently_active` is gone with it);
    /// Bob keeps his; Carol's fields of the wrong JSON type are absent while she is still listed; an event without a
    /// sender is not recorded.
    @Test func presenceOfEveryResponseIsKeptPerUserWithTheNewestReportWinning() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let first = [
            SyntheticSync.presence(sender: "@alice:example.org", content: #"{"presence":"unavailable","currently_active":false}"#),
            SyntheticSync.presence(sender: "@bob:example.org", content: #"{"presence":"online","currently_active":true}"#),
            SyntheticSync.presence(sender: "@carol:example.org", content: #"{"presence":5,"currently_active":"yes"}"#),
            #"{"type":"m.presence","content":{"presence":"online"}}"#,
        ]
        let second = [SyntheticSync.presence(sender: "@alice:example.org", content: #"{"presence":"offline"}"#)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", presence: first)))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", presence: second)))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let server = local.server
        let ephemeral = EphemeralState()
        let alice = try UserId("@alice:example.org")
        let bob = try UserId("@bob:example.org")
        let carol = try UserId("@carol:example.org")

        // Act
        _ = try await local.run(observer: LoopObserver(), time: .system, ephemeral: ephemeral) { server.requests.count >= 3 }
        let presence = ephemeral.snapshot().presence

        // Assert
        #expect(Set(presence.keys) == [alice, bob, carol])
        #expect(presence[alice]?.state == "offline")
        #expect(presence[alice]?.currentlyActive == nil)
        #expect(presence[bob]?.state == "online")
        #expect(presence[bob]?.currentlyActive == true)
        #expect(presence[carol].map { $0.state == nil && $0.currentlyActive == nil } == true)
    }
}
