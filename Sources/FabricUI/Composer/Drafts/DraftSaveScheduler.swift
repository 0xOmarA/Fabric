internal import FabricPresentation

/// Saves a composer's draft 2 s after its last change (ES 1.8.6 rule 8).
///
/// Every change starts a wait; a wait whose change is no longer the latest ends without saving, so only the last
/// change of a burst saves, once. Sending or clearing cancels the pending save. The wait is a function handed in,
/// `Task.sleep` in the app and a gate the test opens in tests, so the rule is checked without real time.
///
/// ```swift
/// saver.changed(on: tasks) { [weak self] in await self?.saveDraft() }
/// ```
final class DraftSaveScheduler {
    /// How long after the last change the draft is saved.
    static let delay = Duration.seconds(2)

    /// Waits for a duration; returns early when cancelled.
    private let wait: @Sendable (Duration) async -> Void
    /// The number of the latest change.
    private var latest: UInt64 = 0

    /// A scheduler waiting with `wait`.
    init(wait: @escaping @Sendable (Duration) async -> Void) {
        self.wait = wait
    }

    /// Records a change and saves with `save` once no later change arrived within the delay.
    func changed(on tasks: ModelTasks, save: @escaping @MainActor () async -> Void) {
        latest &+= 1
        let change = latest
        let wait = self.wait
        tasks.spawn { [weak self] in
            await wait(Self.delay)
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
