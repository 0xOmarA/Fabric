import FabricAPI
import FabricE2EE
import FabricTestTime
import Synchronization

/// Production's `BackupRowWaiter` with its waits on this device's key upload counted and bounded, for the identity
/// operation tests of EI 1.12's device signature.
///
/// The first `bound` waits are production's; every later one holds at a gate nothing opens until the engine's
/// cancellation lets it go. An operation that waits again and again (a wait that returns at once while the keys are
/// still on their way, a `drain` that never plans the signature again) commits in a loop that never reaches quiescence,
/// so `runUntilQuiescent()` would not return before the runner's watchdog; held at the gate it does, and the test fails
/// on `deviceKeyWaits` instead (docs/TESTING.md 2, "Waiting").
final class CountedKeyUploadWaits: BackupProgressWaiting {
    /// Production's waiter.
    private let base: BackupRowWaiter
    /// Waits passed on to production's waiter before later ones hold.
    private let bound: Int
    /// Device-key waits so far.
    private let waits = Mutex(0)
    /// Where the waits beyond `bound` hold; never opened.
    private let beyondBound = ClockFreeLatch()

    /// `base`, with at most `bound` device-key waits passed on.
    init(_ base: BackupRowWaiter, bound: Int = 4) {
        self.base = base
        self.bound = bound
    }

    /// The device-key waits so far, held ones included.
    var deviceKeyWaits: Int {
        waits.withLock { $0 }
    }

    /// Production's.
    func pause(for duration: Duration) async {
        await base.pause(for: duration)
    }

    /// Production's.
    func awaitRestore(of version: BackupVersionID) async -> RestoreWaitEnd {
        await base.awaitRestore(of: version)
    }

    /// Production's.
    func awaitUploadDrain(to version: BackupVersionID, own: OwnDevice) async -> UploadWaitEnd {
        await base.awaitUploadDrain(to: version, own: own)
    }

    /// Production's.
    func awaitSyncedBackupKeyChange(within bound: Duration) async {
        await base.awaitSyncedBackupKeyChange(within: bound)
    }

    /// Production's while at most `bound` waits were made; later ones hold until cancelled.
    func awaitDeviceKeyUpload() async {
        let count = waits.withLock { count in
            count += 1
            return count
        }
        guard count <= bound else {
            await beyondBound.pass()
            return
        }
        await base.awaitDeviceKeyUpload()
    }
}
