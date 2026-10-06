import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The send queue's durability against tuwunel through the fault proxy (DC 12.2, 12.4, backbone 4.5): exactly
/// once, in queue order, with identical transaction IDs on every attempt. The oracle is tuwunel's own history
/// (`/messages` paged to the start) and the proxy's request log.
@Suite(.scratchDirectory)
struct SendDurabilityTests {
    /// BB-A15: the proxy forwards the `PUT` and drops its response; after a restart the send goes out again with the
    /// same transaction ID and the same bytes, and the server holds exactly one event.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func sendResumesWithSameTransactionId() async throws {
        try await EngineFixture.with(suite: "w71-resume") { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Resume")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "/send/m\\.room\\.message/"), .dropAfterForward, times: 1)
            let send = try SendRoomEventCommand.text("exactly once", in: room)

            // Act
            try await first.running { _ in
                try await first.submit(send)
                try await eventually("the dropped PUT reached the server", timeout: .seconds(30)) {
                    try await fixture.sent("m.room.message", in: room).count == 1
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(send.transaction, "the send is recorded") { isSent($0) || $0 == nil }
            }
            let events = try await fixture.sent("m.room.message", in: room)
            let puts = setup.sender.puts
            await second.release()

            // Assert
            #expect(events.map(\.body) == ["exactly once"])
            #expect(events.map(\.transaction) == [send.transaction.rawValue])
            #expect(puts.count >= 2)
            #expect(Set(puts.map(\.transaction)) == [send.transaction])
            #expect(Set(puts.map(\.body)).count == 1)
        }
    }
}
