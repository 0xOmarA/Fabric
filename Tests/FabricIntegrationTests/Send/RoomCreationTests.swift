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

/// Room creation against tuwunel through the fault proxy (DC 12.1, backbone 4.5, D11): a creation whose response
/// was lost is found by its idempotency key before anything is retried.
@Suite(.scratchDirectory)
struct RoomCreationTests {
    /// BB-A19 (C50): the proxy forwards `POST /createRoom` and drops the response; Fabric finds the room by the key in
    /// its `m.room.create`, records it, and never posts a second creation.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func createRoomOutcomeUnknownIsVerifiedBeforeRetry() async throws {
        try await EngineFixture.with(suite: "w71-create") { fixture in
            // Arrange
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            _ = try await fixture.net.proxy.addRule(.exactPath("/_matrix/client/v3/createRoom", method: .post), .dropAfterForward, times: 1)
            let command = CreateRoomCommand(request: CreateRoomRequest(name: "Created once"))
            let before = Set(try await fixture.joinedRooms())

            // Act
            let created = try await owner.running(sync: .off) { run in
                let intent = try await owner.submit(command, lane: .independent)
                let outcome = try await Deadline.await(.seconds(60), "the creation settles") { await run.engine.handle(for: intent).outcome() }
                let room = try await owner.read { snapshot throws(StoreFailure) in try RoomCreations.room(of: intent, in: snapshot) }
                return CreatedRoom(outcome: outcome, room: room)
            }
            let joined = Set(try await fixture.joinedRooms()).subtracting(before)
            let posts = try await fixture.net.proxy.counters().requests["POST /_matrix/client/v3/createRoom"]
            await owner.release()

            // Assert
            #expect(created.outcome == .succeeded)
            #expect(joined.count == 1)
            #expect(created.room.roomID.map { joined.contains($0) } == true)
            #expect(posts == 1)
        }
    }
}

/// What a creation settled with.
struct CreatedRoom: Sendable {
    /// The intent's outcome.
    let outcome: IntentOutcome
    /// The room it reports.
    let room: Knowledge<RoomId>
}

/// The room ID a creation reports, as text.
extension Knowledge where Value == RoomId {
    /// The ID when known.
    var roomID: String? {
        guard case .known(let room) = self else {
            return nil
        }
        return room.rawValue
    }
}
