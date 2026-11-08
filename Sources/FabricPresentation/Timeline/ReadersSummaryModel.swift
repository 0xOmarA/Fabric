package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation
internal import os

/// Who has read the account's newest own message in the main timeline or an open thread (DESIGN C8 status line, C22
/// readers popover; spec `receipts.md`): other users' `m.read` receipts projected onto that message
/// (`OwnMessageReaders`), with each reader's name in the room, newest receipt first, and in a one-to-one room the
/// reader's receipt time.
///
/// It is a published value of its own beside the timeline's rows, read again on `othersReceipts` commits (and on
/// timeline, membership and summary commits, which can change the newest own message, the names or the room's size),
/// so receipt traffic never lays rows out again (ES PERF-15 `receiptChangesDoNotRelayoutRows`).
///
/// ```swift
/// let readers = ReadersSummaryModel(room: room, thread: .main, account: me, readers: surface.readers, feed: surface.feed)
/// if case .readers(let shown) = readers.summary { statusLine.readers = shown }
/// ```
package final class ReadersSummaryModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The model's listener.
    private let tasks: ModelTasks
    /// The feed subscription, owned here so it leaves the feed the moment the model goes, not when its listener next
    /// runs.
    private let subscription: ChangeSubscription
    /// The summary shown now.
    private var stored = ReadersSummary.noOwnMessage
    /// How many reads the model has applied.
    private var storedApplications: UInt64 = 0
    /// Tests waiting for a number of applications.
    private var waiters: [ReadersWaiter] = []
    /// The read the listener repeats.
    private let reading: ReadersRead
    /// Whether the listener runs.
    private var listening = ReadStart.whenAsked

    /// The readers of the newest own message of `room`'s `thread` for `account`, read through `readers` and woken by
    /// `feed`, from now or, with `start` `.whenAsked`, from the first `start()`.
    package init(
        room: RoomId, thread: ThreadSelection, account: UserId, readers: any SnapshotReading, feed: ChangeFeed, start: ReadStart = .atOnce
    ) {
        tasks = ModelTasks(census: feed.census)
        subscription = feed.subscribe([.othersReceipts, .timeline, .membership, .summary])
        reading = ReadersRead(room: room, thread: thread, account: account, readers: readers)
        if start == .atOnce {
            self.start()
        }
    }

    /// Starts reading, once: the timeline asks when its first rows show, so a cold room's first rows wait for no read
    /// but the window's (ES-B3).
    package func start() {
        guard listening == .whenAsked else {
            return
        }
        listening = .atOnce
        let wakeups = subscription.wakeups
        let reading = reading
        tasks.spawn { [weak self] in
            self?.apply(await reading.current())
            for await _ in wakeups {
                _ = self?.subscription.drain()
                self?.apply(await reading.current())
            }
        }
    }

    /// The readers of the newest own message.
    package var summary: ReadersSummary {
        registrar.access(self, keyPath: \.summary)
        return stored
    }

    /// How many reads the model has applied (tests and diagnostics).
    package var applications: UInt64 {
        registrar.access(self, keyPath: \.applications)
        return storedApplications
    }

    /// Returns once the model has applied at least `count` reads, or the calling task is cancelled.
    package func applied(atLeast count: UInt64) async {
        guard storedApplications < count, !Task.isCancelled else {
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            waiters.append(ReadersWaiter(count: count, resumer: resumer))
        }
    }

    /// Shows `summary` and wakes the waiters it satisfies.
    private func apply(_ summary: ReadersSummary) {
        if summary != stored {
            registrar.withMutation(of: self, keyPath: \.summary) {
                stored = summary
            }
        }
        registrar.withMutation(of: self, keyPath: \.applications) {
            storedApplications &+= 1
        }
        let reached = waiters.filter { $0.count <= storedApplications }
        waiters.removeAll { $0.count <= storedApplications }
        for waiter in reached {
            waiter.resumer.resume(returning: ())
        }
    }
}

/// The readers of the newest own message, or why none show.
nonisolated package enum ReadersSummary: Sendable, Equatable {
    /// The timeline holds no own message.
    case noOwnMessage
    /// The newest own message and who read it (possibly nobody yet: the line then says "Delivered").
    case readers(ShownReaders)
}

/// The newest own message's readers as the status line shows them.
nonisolated package struct ShownReaders: Sendable, Equatable {
    /// The message.
    package let event: EventId
    /// The readers, newest receipt first, with their names.
    package let readers: [NamedReader]
    /// Whether the room is one-to-one.
    package let room: ReaderRoomSize

    /// Readers of `event` in a room of `room`'s size, newest receipt first.
    package init(event: EventId, readers: [NamedReader], room: ReaderRoomSize) {
        self.event = event
        self.readers = readers
        self.room = room
    }

    /// How many people read it.
    package var count: Int {
        readers.count
    }

    /// When the other person read it, in a one-to-one room where they did ("Read 9:41 AM").
    package var oneToOneReadTime: OneToOneReadTime {
        guard case .oneToOne = room, let reader = readers.first else {
            return .notShown
        }
        guard let time = reader.reader.readAt else {
            return .readWithoutTime
        }
        return .readAt(time)
    }
}

/// The time a one-to-one status line shows.
nonisolated package enum OneToOneReadTime: Sendable, Equatable {
    /// Not a one-to-one room, or not read yet.
    case notShown
    /// Read, at this instant of the server's clock.
    case readAt(ServerInstant)
    /// Read; the receipt carried no time.
    case readWithoutTime
}

/// One reader with their name in the room.
nonisolated package struct NamedReader: Sendable, Equatable {
    /// The reader and their receipt time.
    package let reader: MessageReader
    /// Their disambiguated name, when the summary projection named them.
    package let name: MemberNameLookup

    /// A reader with their name.
    package init(reader: MessageReader, name: MemberNameLookup) {
        self.reader = reader
        self.name = name
    }
}

/// A test waiting for the model's applications.
private struct ReadersWaiter {
    /// The count it waits for.
    let count: UInt64
    /// Ends its tracked wait (backbone 3.7), so a test parked here is idle to a manual clock.
    let resumer: TrackedResumer<Void, Never>
}

/// Reads the summary in one snapshot, off the main actor.
nonisolated private struct ReadersRead: Sendable {
    /// The room.
    let room: RoomId
    /// The timeline.
    let thread: ThreadSelection
    /// The account's own user.
    let account: UserId
    /// The store's readers.
    let readers: any SnapshotReading

    /// The current summary; nothing when the store cannot be read now.
    @concurrent func current() async -> ReadersSummary {
        let room = room
        let thread = thread
        let account = account
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> ReadersSummary in
                guard case .interned(let nid) = try snapshot.lookup(room) else {
                    return .noOwnMessage
                }
                let scope: TimelineScope
                switch thread {
                case .main:
                    scope = .main
                case .thread(let root):
                    guard case .interned(let reference) = try snapshot.lookup(root) else {
                        return .noOwnMessage
                    }
                    scope = .thread(root: reference.nid)
                }
                guard case .readers(let list) = try OwnMessageReaders.read(room: nid, scope: scope, account: account, in: snapshot) else {
                    return .noOwnMessage
                }
                let named = try list.readers.map { reader throws(StoreFailure) in
                    NamedReader(reader: reader, name: try RoomSummaryRead.memberName(of: reader.user, in: room, snapshot: snapshot))
                }
                return .readers(ShownReaders(event: list.event, readers: named, room: list.room))
            }.value
        } catch {
            Log.ui.error("the readers of the newest own message could not be read: \(String(describing: error), privacy: .public)")
            return .noOwnMessage
        }
    }
}
