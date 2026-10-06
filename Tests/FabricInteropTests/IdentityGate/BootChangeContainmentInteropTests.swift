import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The boot-change containment of a restore the server marker cannot see (EI 1.7, attacks R2-INTEGRITY-12,
/// R2-NOTIFICATIONS-12), checked by vodozemac (EI 4.1 level L2).
@Suite(.scratchDirectory)
struct BootChangeContainmentInteropTests {
    /// A send is held between `prepareShares` and `encrypt` when store and Keychain are snapshotted. In the
    /// timeline that follows, the held send encrypts with its prepared session and goes out. The snapshot is
    /// then reverted, which takes a reboot: the new owner's acquisition marks the session retiring and its gate
    /// is confirmed against the marker, so the restored held send is refused (`sessionReplaced`), re-prepared
    /// on a new session and encrypted there. vodozemac opens both ciphertexts from Fabric's own inbound copies
    /// and sees no (session, index) pair twice.
    @Test(.timeLimit(.minutes(2)))
    func bootChangeRetiresSessionOfSendPreparedBeforeSnapshot() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let room = try RoomId("!snapshot:fabric.test")
            let bob = try UserId("@bob:fabric.test")
            let unit = try await EncryptionUnit.create(room: room, members: [bob])
            try await unit.addDeviceWithSession(try DeviceId("BOBPHONE"), of: bob)
            let held = IntentID.random()
            let prepared = try await unit.preparedSession(room, send: held)
            let content = try OutgoingContent.text("held across the snapshot")
            let marker = MemoryMarker(device: unit.core.own.device)
            await SnapshotUnit.close(unit)
            let snapshot = try SnapshotUnit.snapshot(unit)
            let discardedOwner = try await SnapshotUnit.reopen(unit, marker: marker)
            let discarded = try await discardedOwner.unit.encrypt(content, in: room, with: prepared)
            await SnapshotUnit.close(discardedOwner.unit)
            try SnapshotUnit.restore(snapshot, into: unit)
            let restoredOwner = try await SnapshotUnit.reopen(unit, marker: marker)
            let restored = restoredOwner.unit
            let acquisition = try await restoredOwner.acquire(in: try BootSessionID(bytes: Array(repeating: 0x0B, count: 16)))
            try await restored.core.settle()

            // Act
            let refused = try await restored.encrypt(content, in: room, with: prepared)
            let reprepared = try await restored.preparedSession(room, send: held)
            let retried = try await restored.encrypt(content, in: room, with: reprepared)

            // Assert
            guard case .bootSessionChanged = acquisition else {
                Issue.record("expected a boot-session change, got \(acquisition)")
                return
            }
            #expect(try await restoredOwner.gateState() == .confirmed)
            #expect(refused == .sessionReplaced)
            #expect(reprepared != prepared)
            guard case .encrypted(let first) = discarded, case .encrypted(let second) = retried else {
                Issue.record("expected both timelines to encrypt, got \(discarded) and \(retried)")
                return
            }
            let firstOpening = try await MegolmOpening.importing(try await restored.exportedOwnCopy(of: prepared), into: oracle)
            let secondOpening = try await MegolmOpening.importing(try await restored.exportedOwnCopy(of: reprepared), into: oracle)
            let openedFirst = try #require(try await firstOpening.open(first))
            let openedSecond = try #require(try await secondOpening.open(second))
            let pairs = [
                SessionIndex(session: first.session.sessionId.rawValue, index: openedFirst.index),
                SessionIndex(session: second.session.sessionId.rawValue, index: openedSecond.index),
            ]
            #expect(Set(pairs).count == 2)
            #expect(openedFirst.payload == content.payload(in: room))
            #expect(openedSecond.payload == content.payload(in: room))
            await SnapshotUnit.close(restored)
        }
    }
}

/// One (session, message index) pair vodozemac reported.
struct SessionIndex: Hashable, Sendable {
    /// The Megolm session ID.
    let session: String
    /// The message index.
    let index: Int64
}
