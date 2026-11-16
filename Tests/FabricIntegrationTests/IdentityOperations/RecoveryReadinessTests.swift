import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricWork
import Foundation
import Synchronization
import Testing

/// Whether this Mac can write recovery (`SecretStorageReadiness`), which first run reads to decide whether Keep Your
/// Messages Safe can work (F7). Between this Mac's own identity upload and the step that confirms it, the published keys
/// are held only in the operation's material: that is this Mac's identity in a moment, never "not held here".
extension IdentityOperationTests {
    /// The bootstrap's upload has been answered and the published keys read back into the store, before the operation
    /// confirms them: readiness waits; once it succeeded, it is ready.
    @Test
    func readinessWaitsWhileThisMacsOwnUploadIsUnconfirmed() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let device = scenario.device
            let server = scenario.server
            let alice = scenario.alice
            let between = Mutex<SecretStorageReadiness?>(nil)
            device.sender.after(RequestMatch(.uploadCrossSigningKeys)) {
                try await device.mirrorOwnKeys(from: server, as: alice)
                let read = try await device.readiness()
                between.withLock { $0 = read }
            }

            // Act
            let run = try await device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let after = try await device.readiness()

            // Assert
            #expect(outcome == .succeeded)
            #expect(between.withLock { $0 } == .waitingForIdentity)
            #expect(after == .ready)
        }
    }
}

extension IdentityDevice {
    /// Whether this device can write recovery now.
    func readiness() async throws -> SecretStorageReadiness {
        let own = self.own
        return try await store.read { txn throws(StoreFailure) in try SecretStorageReadiness.of(own, in: txn) }
    }
}
