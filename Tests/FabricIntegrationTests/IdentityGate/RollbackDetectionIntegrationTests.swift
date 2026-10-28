import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// Rollback and copy detection at acquisition (C13, C101; EI 1.7): the custody watermark mirrored into the
/// Keychain item catches a store restored alone, the host UUID catches a store moved to another Mac, and the
/// server marker catches a store restored together with its Keychain item. Each retirement is recorded in the
/// registry before the store produces any outbound output. Level L1 (tuwunel, nio, the fault proxy).
@Suite(.scratchDirectory)
struct RollbackDetectionIntegrationTests {
    /// The store directory is copied while no owner holds it, with a key upload queued in it; the next owner
    /// (same boot session) settles that upload, then sends 30 encrypted messages to nio, so the Keychain mirror
    /// moves past the copy; the copy is then put back. The upload settles before the sends because each send
    /// stops its engine the way a killed process stops: an upload answered but not yet recorded would be sent
    /// again by the next send's engine and counted twice. The next acquisition retires the store as rolled back
    /// (the mirror ahead on both reads) and records it in the registry, and the proxy sees no room event,
    /// to-device message, key upload or claim from the restored store (R2-INTEGRITY-03). The integration variant
    /// of the C13 row; the system variant with real sends runs in W10.3.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUse() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let nio = try await scenario.nio(try await scenario.register("bob"))
            let room = try await scenario.encryptedRoom(createdBy: nio)
            try await scenario.send("before the copy", to: room)
            try await scenario.device.owner.queueKeyUpload()
            await scenario.device.release()
            let copy = try scenario.device.snapshotStore(named: "directory-copy")
            let mirroredAtCopy = scenario.device.keychainWatermark ?? 0
            try await scenario.device.acquire()
            let liveAfterAcquire = try await scenario.device.owner.liveIntentKinds()
            let uploadsBefore = scenario.sender.requests(.uploadKeys).count
            try await scenario.device.owner.settle()
            let uploadsOfQueued = scenario.sender.requests(.uploadKeys).count - uploadsBefore
            for index in 0..<30 {
                try await scenario.send("after the copy \(index)", to: room)
            }
            try await scenario.device.owner.settle()
            let uploadsOfSends = scenario.sender.requests(.uploadKeys).count - uploadsBefore - uploadsOfQueued
            await scenario.device.release()
            let mirroredAfterUse = scenario.device.keychainWatermark ?? 0
            try scenario.device.restoreStore(copy)
            let mark = try await scenario.logMark()

            // Act
            let acquisition = try await scenario.device.acquireAndRun()

            // Assert
            await nio.stop()
            #expect(liveAfterAcquire.contains(UploadKeysKind.id.rawValue))
            #expect(uploadsOfQueued == 1)
            #expect(uploadsOfSends == 0)
            #expect(mirroredAfterUse >= mirroredAtCopy + 31)
            #expect(acquisition == .refused(.retired(.rolledBack(.keychainAhead))))
            #expect(try await scenario.device.stage() == .retired(.rolledBack(.keychainAhead)))
            #expect(try await scenario.outbound(since: mark).isEmpty)
        }
    }

    /// The store and its Keychain item are snapshotted together; ten messages follow, a reboot's acquisition
    /// advances the server marker past the snapshot, and then both are reverted with another reboot, as a
    /// volume snapshot revert does. The custody check finds the pair consistent, the boot change pends the
    /// gate, and the confirmation reads a marker naming this store at a higher watermark: the store is retired
    /// as rolled back by the server marker, no outbound output leaves, and the marker is left as the newer
    /// timeline wrote it (C13, C37). The doc row's last step, a new login decrypting from the key backup, needs
    /// the key backup of a later package and is not part of this variant.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func restoredStoreAndKeychainDetectedByServerMarker() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            let nio = try await scenario.nio(try await scenario.register("bob"))
            let room = try await scenario.encryptedRoom(createdBy: nio)
            try await scenario.send("before the snapshot", to: room)
            await scenario.device.release()
            let storeSnapshot = try scenario.device.snapshotStore(named: "volume-snapshot")
            let itemSnapshot = try #require(scenario.device.keychain.value(of: scenario.device.item))
            try await scenario.device.acquire()
            for index in 0..<10 {
                try await scenario.send("after the snapshot \(index)", to: room)
            }
            await scenario.device.release()
            scenario.device.host.reboot()
            try await scenario.device.acquireAndRun()
            await scenario.device.release()
            let markerBefore = try await scenario.markerOnServer()
            let markerWatermark = try #require(try await scenario.markerWatermark())
            try scenario.device.restoreStore(storeSnapshot)
            scenario.device.keychain.place(scenario.device.item, bytes: itemSnapshot)
            scenario.device.host.reboot()
            let mark = try await scenario.logMark()

            // Act
            let acquisition = try await scenario.device.acquireAndRun()

            // Assert
            await nio.stop()
            guard case .owned(.bootSessionChanged) = acquisition else {
                Issue.record("expected the reverted pair to be acquired in a new boot session, got \(acquisition)")
                return
            }
            let restoredBinding = try await scenario.device.owner.binding()
            #expect(restoredBinding.watermark.value < UInt64(markerWatermark))
            #expect(restoredBinding.gate == .pending)
            #expect(try await scenario.device.stage() == .retired(.rolledBack(.serverAhead)))
            #expect(try await scenario.outbound(since: mark).isEmpty)
            #expect(try await scenario.markerOnServer() == markerBefore)
        }
    }

    /// The store and its Keychain item arrive on another Mac (Migration Assistant moves both), with a key upload
    /// queued. The custody check retires the store as copied before any Olm use: the registry records it, the
    /// store's bytes are untouched and the proxy sees no key upload, claim, to-device message or room event
    /// (C13, C101).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func copiedStoreIsRetiredBeforeAnyOlmUse() async throws {
        try await GateScenario.with { scenario in
            // Arrange
            try await scenario.device.owner.queueKeyUpload()
            await scenario.device.release()
            let digestBefore = try scenario.device.storeDigest()
            scenario.device.host.becomeAnotherMac()
            let mark = try await scenario.logMark()

            // Act
            let acquisition = try await scenario.device.acquireAndRun()

            // Assert
            #expect(acquisition == .refused(.retired(.copiedFromAnotherMac)))
            #expect(try await scenario.device.stage() == .retired(.copiedFromAnotherMac))
            #expect(try scenario.device.storeDigest() == digestBefore)
            #expect(try await scenario.outbound(since: mark).isEmpty)
        }
    }
}
