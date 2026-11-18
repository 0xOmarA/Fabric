import FabricCore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A send whose echo is stored before the server's answer to its `PUT` is recorded (`SendRecording`: an echo already
/// stored deletes the row, which never reads `sent`), the order a loaded Mac makes likely: the message is sent, its row
/// is gone, and the store links its transaction to the event the server stored. A test that needs the event's ID reads
/// it through that link (`SendOwner.sentEvent`); `NothingInClearWireTests` took a row gone for a send that never went
/// (2026-11-18, a batch's whole run at a load near 40).
@Suite(.scratchDirectory)
struct EchoBeforeAnswerTests {
    /// The answer to the first message's `PUT` is held at the proxy until sync has placed its echo and the row is gone;
    /// then it is released. The row never read `sent`, and the event the send is found as is the one the server stored.
    @Test func aSendWhoseEchoComesBeforeItsAnswerIsFoundByItsEvent() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let send = try SendRoomEventCommand.text("its echo comes first", in: room)
            let proxy = fixture.net.proxy
            _ = try await proxy.addRule(
                ProxyMatch(method: .put, path: "^/_matrix/client/v3/rooms/[^/]+/send/m.room.encrypted/"), .hold(name: "answer", until: .release), times: 1)

            // Act
            let found = try await owner.running { _ in
                try await owner.submit(send)
                try await owner.until("the send's answer is held", sending: send.transaction) {
                    try await proxy.awaitPending(.holdsNamed("answer"), .atLeast(1))
                } reached: {
                    let pending = try await proxy.pending()
                    return pending.holds.contains("answer") ? pending : nil
                }
                let placed = try await owner.waitForArrival(send.transaction, "the echo placed while the answer is held") { $0 == nil }
                _ = try await proxy.release(name: "answer")
                return (placed: placed, event: try await owner.sentEvent(send.transaction, "the send whose echo came first"))
            }
            await owner.release()
            await bob.stop()
            let atServer = try await fixture.history(of: room).filter { $0.sender == fixture.alice && $0.type == "m.room.encrypted" }.map(\.id)

            // Assert
            #expect(found.placed == nil, "the row was still there when its echo was stored: \(String(describing: found.placed))")
            #expect([found.event.rawValue] == atServer, "found \(found.event), the server holds \(atServer)")
        }
    }
}
