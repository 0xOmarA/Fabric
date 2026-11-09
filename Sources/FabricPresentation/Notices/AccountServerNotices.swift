internal import FabricCore
package import FabricStore
package import FabricSync
internal import Observation
internal import os

/// The account's active server notices as the window holds them (DC 9.9, 9.11; `server_notices.md`; ES 3.2; W14.13's
/// banner and dialog, W14.8's pinned list): an observable value over `ActiveServerNoticesReading` on the account's UI
/// reader pool.
///
/// Once started it subscribes to the account's feed (`ActiveServerNoticesReading.interest`) before its first read, so
/// no commit between them is missed, and reads again after every commit that `touches` says concerns the notices: a
/// pin, the room's `m.tag`, a membership, a decryption, a redaction, an edit or a fetch. After each read it fetches the
/// notices rooms' pins the store lacks through the account's event loader, in the background; a fetch that stores an
/// event or records an outcome commits, which brings the next read, and the loader's single flight, negative cache and
/// retry instants decide whether a request goes out, so no fetch repeats while it fails.
///
/// ```swift
/// session.serverNotices.start()
/// banner.show(session.serverNotices.current.notices)
/// ```
package final class AccountServerNotices: Observable {
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's change feed.
    private let feed: ChangeFeed
    /// Fetches the missing pins.
    private let events: any EventFetching
    /// The read.
    private let reading: ActiveServerNoticesReading
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The listener task.
    private let tasks: ModelTasks
    /// Whether `start` ran.
    private var started = WatchStart.notStarted
    /// The notices shown.
    private var stored = ActiveServerNotices.none
    /// The store version of the last read.
    private var storedRead = NoticesRead.notRead

    /// The notices of the account whose store `readers` and `feed` serve, fetching through `events`.
    package init(readers: ReaderPool, feed: ChangeFeed, events: any EventFetching) {
        tasks = ModelTasks(census: feed.census)
        self.readers = readers
        self.feed = feed
        self.events = events
        reading = ActiveServerNoticesReading(plaintext: DecryptedRelationPlaintext())
    }

    /// The active notices as last read.
    package var current: ActiveServerNotices {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// The store version the shown notices were read at, so a test (or a diagnostic) can tell that the watcher has read
    /// past a commit it knows of.
    package var lastRead: NoticesRead {
        registrar.access(self, keyPath: \.lastRead)
        return storedRead
    }

    /// Starts reading and following the notices; a second call changes nothing.
    package func start() {
        guard case .notStarted = started else {
            return
        }
        started = .started
        let subscription = feed.subscribe(ActiveServerNoticesReading.interest)
        tasks.spawn { [weak self] in
            await self?.refresh()
            for await _ in subscription.wakeups {
                if subscription.drain().contains(where: { ActiveServerNoticesReading.touches($0.changes) }) {
                    await self?.refresh()
                }
            }
        }
    }

    /// Stops following the notices (the account left); a later `start` changes nothing.
    package func stop() {
        started = .started
        tasks.cancelAll()
    }

    /// The number of tasks the watcher still owns (tests check it returns to zero).
    package var runningTasks: Int {
        tasks.count
    }

    /// Reads the notices, shows them, and fetches the pins the store lacks; a failed read keeps what is shown.
    private func refresh() async {
        let reading = reading
        let versioned: Versioned<ActiveServerNotices>
        do {
            versioned = try await readers.read { snapshot throws(StoreFailure) in try reading.read(in: snapshot) }
        } catch {
            Log.ui.error("the active server notices could not be read: \(String(describing: error), privacy: .public)")
            return
        }
        let read = versioned.value
        if read != stored {
            registrar.withMutation(of: self, keyPath: \.current) {
                stored = read
            }
        }
        registrar.withMutation(of: self, keyPath: \.lastRead) {
            storedRead = .read(at: versioned.version)
        }
        for missing in read.missing {
            _ = await events.fetch(missing.event, in: missing.room)
        }
    }
}

/// Whether the notices were read yet, and at which store version.
package enum NoticesRead: Sendable, Equatable {
    /// Not yet.
    case notRead
    /// Last read at this version.
    case read(at: StoreVersion)

    /// Whether the last read saw `version` or a later one.
    package func covers(_ version: StoreVersion) -> Bool {
        switch self {
        case .notRead: false
        case .read(let at): at >= version
        }
    }
}

/// Whether a watcher was started.
private enum WatchStart {
    /// Not yet.
    case notStarted
    /// Started.
    case started
}
