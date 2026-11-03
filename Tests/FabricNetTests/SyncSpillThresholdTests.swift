import FabricAPI
import FabricCore
import FabricNet
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Where the coordinator sends a `/sync` body of an account whose spill location names a threshold (backbone 2.1,
/// DC 6.3 step 3, CR-W13-111): the transport is told to spill above exactly that threshold into the account's
/// `staging/spill/sync.json`, and above the production 4 MiB when the location names none.
@Suite(.scratchDirectory)
struct SyncSpillThresholdTests {
    /// A location lowered to 1 KiB makes the coordinator ask the transport to spill the `/sync` body above 1 KiB.
    @Test func syncBodyOfAnAccountSpillsAboveTheThresholdItsLocationNames() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "lowered"))
        let threshold = try SpillThreshold(bytes: 1_024)
        let fixture = try CoordinatorFixture(spill: .accounts(paths, above: threshold), responder: { _ in .emptyObject })

        // Act
        _ = try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        let destination = fixture.transport.requests.first?.destination

        // Assert
        #expect(destination == .spill(SpillPlan(threshold: 1_024, folder: paths.account(fixture.account).spillFolder, name: .sync)))
    }

    /// A location that names no threshold spills above the production 4 MiB, and a read that is not `/sync` stays in
    /// memory whatever the location.
    @Test func accountLocationWithoutAThresholdSpillsSyncAboveFourMebibytesAndNothingElse() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "standard"))
        let fixture = try CoordinatorFixture(spill: .accounts(paths), responder: { _ in .emptyObject })

        // Act
        _ = try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
        _ = try await fixture.coordinator.send(ForgetRoom(roomId: try RoomId("!r:s")), scope: fixture.scope, options: fixture.options())
        let destinations = fixture.transport.requests.map(\.destination)

        // Assert
        #expect(
            destinations == [
                .spill(SpillPlan(threshold: SpillThreshold.standard.bytes, folder: paths.account(fixture.account).spillFolder, name: .sync)), .memory,
            ])
    }
}
