import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The echo budget of DC 12.8 under load (run by `scripts/test.sh bench`, release build): a message submitted
/// while the store catches up on 300 rooms shows in the outgoing repository within 100 ms, because the echo is
/// rendered from the in-memory submission and the inbox row, never waiting for a sync transaction.
@Suite(.scratchDirectory)
struct SendEchoBudgetTests {
    /// Ten messages submitted during the catch-up of 300 rooms each show within 100 ms of the submission, and each
    /// reaches the store's outgoing row afterwards.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(8)))
    func echoWithin100msDuring300RoomCatchUp() async throws {
        try await EngineFixture.with(suite: "w71-echo") { fixture in
            // Arrange
            var rooms: [RoomId] = []
            for index in 0..<300 {
                rooms.append(try await fixture.createRoom(name: "Catch-up \(index)"))
            }
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            let room = try #require(rooms.first)
            let sends = try (1...10).map { try SendRoomEventCommand.text("echo \($0)", in: room) }

            // Act
            let echoes = try await owner.running { _ in
                var latencies: [Duration] = []
                let submitter = SendSubmitter(submitter: owner.submitter, submissions: setup.submissions)
                let repository = owner.repository
                for send in sends {
                    let start = ContinuousClock.now
                    async let receipt = submitter.submit(send, origin: .ui)
                    try await eventually("the echo shows", timeout: .seconds(5), interval: .milliseconds(1)) {
                        try await repository.items(in: room).contains { $0.transaction == send.transaction }
                    }
                    latencies.append(ContinuousClock.now - start)
                    _ = try await receipt
                    _ = try await owner.importer.importPending()
                }
                let stored = try await repository.items(in: room).filter { $0.source == .store }.map(\.transaction)
                return Echoes(latencies: latencies, stored: stored)
            }
            await owner.release()

            // Assert
            #expect(rooms.count == 300)
            #expect(echoes.latencies.allSatisfy { $0 < .milliseconds(100) }, "\(echoes.latencies)")
            #expect(Set(echoes.stored).isSuperset(of: sends.map(\.transaction)))
        }
    }
}

/// What the echo measurement found.
struct Echoes: Sendable {
    /// Submission to visible echo, per message.
    let latencies: [Duration]
    /// The items the store's rows show afterwards.
    let stored: [TransactionId]
}
