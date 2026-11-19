internal import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricSync
internal import os
internal import Synchronization

/// Says every refused change of the person's settings that no pane follows, and takes it off its document's lane
/// (DC 13.2, C54): a refused edit is the head of its document's serial lane, and every later edit of the document waits
/// behind it until it is removed, so a choice made after a refusal would never reach the server while nothing on screen
/// said why. Each commit reads the refused edits again (`RefusedDocumentEdits`); one whose intent a pane follows
/// (`FollowedEdits`) is that pane's to say, at its control; any other is handed to `refused`, which the session turns into
/// a line in the window's health footer, and then removed (`FailedIntentDismissal`). Each refusal is said once.
///
/// It is not an alert: the line waits in the footer until the person closes it, whatever they were doing.
///
/// ```swift
/// let watcher = RefusedSettingEdits(surface: surface)
/// watcher.refused = { change in health.refused(change) }
/// watcher.start()
/// ```
@MainActor
package final class RefusedSettingEdits {
    /// The account's store.
    private let readers: ReaderPool
    /// The account's change feed.
    private let feed: ChangeFeed
    /// The edits a pane follows.
    private let followed: FollowedEdits
    /// Removes a refused edit once said.
    private let dismissal: FailedIntentDismissal
    /// The reads.
    private let tasks: ModelTasks
    /// The refused edits already said.
    private var said: Set<IntentID> = []
    /// Whether `start()` ran.
    private var started = false
    /// Told each refused change no pane follows, oldest first.
    package var refused: (RefusedChange) -> Void = { _ in }

    /// The watcher of the account `surface` opened.
    package convenience init(surface: AccountSurface) {
        self.init(readers: surface.readers, feed: surface.feed, followed: surface.followedEdits, dismissal: FailedIntentDismissal(owner: surface.owner))
    }

    /// A watcher of its parts.
    init(readers: ReaderPool, feed: ChangeFeed, followed: FollowedEdits, dismissal: FailedIntentDismissal) {
        self.readers = readers
        self.feed = feed
        self.followed = followed
        self.dismissal = dismissal
        tasks = ModelTasks(census: feed.census)
    }

    /// Reads the refused edits now and at every commit; calling it again changes nothing.
    package func start() {
        guard !started else {
            return
        }
        started = true
        let subscription = feed.subscribeToEveryCommit()
        tasks.spawn { [weak self] in
            await self?.check()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.check()
            }
        }
        let releases = followed.releases
        tasks.spawn { [weak self] in
            for await _ in releases { await self?.check() }
        }
    }

    /// Stops reading (the account left).
    package func stop() {
        tasks.cancelAll()
    }

    /// Says and removes each refused edit not yet said that no pane follows.
    private func check() async {
        let read: [RefusedDocumentEdit]
        do {
            read = try await readers.read { snapshot throws(StoreFailure) in try RefusedDocumentEdits.read(in: snapshot) }.value
        } catch {
            Log.ui.error("the refused setting changes could not be read: \(cases: error)")
            return
        }
        for edit in read where !said.contains(edit.intent) && !followed.contains(edit.intent) {
            guard !Task.isCancelled else { return }
            said.insert(edit.intent)
            refused(RefusedChange(edit))
            await dismissal.dismiss(edit.intent)
        }
    }
}

/// The edits of the person's settings a pane follows from the moment it records them, whose refusal that pane says at its
/// control (`RefusedSettingEdits` leaves them alone). A pane adds the edit's intent before it submits the command, so the
/// refusal cannot reach the footer first, and removes it once it said the refusal or stopped following.
///
/// ```swift
/// surface.followedEdits.follow(IntentID(command.id))
/// // submit, follow the end, say a refusal at the control
/// surface.followedEdits.release(IntentID(command.id))
/// ```
nonisolated package final class FollowedEdits: Sendable {
    /// The intents followed.
    private let intents = Mutex<Set<IntentID>>([])
    /// Wakes the footer when a pane leaves a change whose refusal may already be in the store.
    private let releaseEvents = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    /// A wake to look for refused edits again.
    var releases: TrackedStream<Void> { releaseEvents.stream }

    /// None followed.
    package init() {}

    deinit { releaseEvents.continuation.finish() }

    /// A pane follows `intent`.
    package func follow(_ intent: IntentID) {
        _ = intents.withLock { $0.insert(intent) }
    }

    /// No pane follows `intent` any more.
    package func release(_ intent: IntentID, mayHaveRefused: Bool = false) {
        _ = intents.withLock { $0.remove(intent) }
        if mayHaveRefused { releaseEvents.continuation.yield(()) }
    }

    /// Whether a pane follows `intent`.
    package func contains(_ intent: IntentID) -> Bool {
        intents.withLock { $0.contains(intent) }
    }
}
