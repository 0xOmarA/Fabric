internal import FabricCore
internal import Foundation
internal import Synchronization

/// The Mac's time zone changes (`NSSystemTimeZoneDidChange`), waited for one at a time: each wait registers an observer,
/// is declared external (backbone 3.7: the wake comes from the system, not from a tracked task) and removes the observer
/// once it ended, so nothing stays registered between waits. A cancelled task's wait ends at once.
///
/// ```swift
/// let changes = SystemTimeZoneChanges(center: .default)
/// while case .changed = await changes.next() { await profile.systemTimeZoneChanged() }
/// ```
final class SystemTimeZoneChanges {
    /// The center the system posts the change to (`.default`; a private one in tests).
    private let center: NotificationCenter
    /// The observer of the wait in progress.
    private var observer: (any NSObjectProtocol)?

    /// Changes as `center` posts them.
    init(center: NotificationCenter) {
        self.center = center
    }

    /// Whether a wait is registered now.
    var isObserving: Bool {
        observer != nil
    }

    /// Waits for the next change of the Mac's time zone, or the calling task's cancellation.
    func next() async -> TimeZoneWaitEnd {
        let pending = PendingWake()
        await withTaskCancellationHandler {
            await ExternalWait.wait(on: "settings.systemTimeZone") { (resumer: TrackedResumer<Void, Never>) in
                pending.hold(resumer)
                observer = center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { _ in
                    _ = resumer.resume(returning: ())
                }
                if Task.isCancelled {
                    _ = resumer.resume(returning: ())
                }
            }
        } onCancel: {
            pending.wake()
        }
        if let observer {
            center.removeObserver(observer)
        }
        observer = nil
        return Task.isCancelled ? .cancelled : .changed
    }
}

/// How a wait for a time zone change ended.
nonisolated enum TimeZoneWaitEnd: Sendable, Equatable {
    /// The Mac's time zone changed.
    case changed
    /// The waiting task was cancelled.
    case cancelled
}

/// The resumer of a wait in progress, which a cancellation ends.
nonisolated private final class PendingWake: Sendable {
    /// The resumer, once the wait registered.
    private let resumer = Mutex<TrackedResumer<Void, Never>?>(nil)

    /// Keeps `resumer` for a cancellation.
    func hold(_ resumer: TrackedResumer<Void, Never>) {
        self.resumer.withLock { $0 = resumer }
    }

    /// Ends the wait, if it registered.
    func wake() {
        _ = resumer.withLock { $0 }?.resume(returning: ())
    }
}
