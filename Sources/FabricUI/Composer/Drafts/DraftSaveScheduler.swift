internal import FabricCore
internal import FabricPresentation

/// Saves a composer's draft 2 s after its last change (ES 1.8.6 rule 8).
///
/// Every change starts a wait; a wait whose change is no longer the latest ends without saving, so only the last
/// change of a burst saves, once. Sending or clearing cancels the pending save. The wait is on the continuous clock of
/// the composer's injected `TimeSource` (backbone 3.7, CR-W13-41), so a test moves a manual clock past the delay and
/// the rule is checked without real time.
///
/// ```swift
/// saver.changed(on: tasks) { [weak self] in await self?.saveDraft() }
/// ```
final class DraftSaveScheduler {
    /// How long after the last change the draft is saved.
    static let delay = Duration.seconds(2)

    /// Measures the delay.
    private let clock: OpenedClock
    /// The number of the latest change.
    private var latest: UInt64 = 0

    /// A scheduler waiting on `clock`.
    init(clock: OpenedClock) {
        self.clock = clock
    }

    /// Records a change and saves with `save` once no later change arrived within the delay.
    func changed(on tasks: ModelTasks, save: @escaping @MainActor () async -> Void) {
        latest &+= 1
        let change = latest
        let clock = clock
        tasks.spawn { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.delay)
            } catch {
                return
            }
            guard let self, self.latest == change, !Task.isCancelled else {
                return
            }
            await save()
        }
    }

    /// Drops the pending save (the message was sent or the composer cleared).
    func cancel() {
        latest &+= 1
    }
}
