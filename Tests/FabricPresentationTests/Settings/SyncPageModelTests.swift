import FabricCore
import FabricPresentation
import Synchronization
import Testing

/// Settings › Sync's model: its order, its shares and counts, when the window shows its status, and the watch that
/// follows a source and passes Try Again on.
@Suite
struct SyncPageModelTests {
    /// The page lists failed, then in progress, not started and done, each group by name as a person reads it
    /// ("Room 2" before "Room 10"); the counts follow the states.
    @Test func thePageListsFailedFirstThenInProgressNotStartedAndDone() throws {
        // Arrange
        let rows = [
            try Self.row("!d:example.org", "Alpha", .done),
            try Self.row("!c:example.org", "Room 10", .notStarted),
            try Self.row("!b:example.org", "Room 2", .notStarted),
            try Self.row("!a:example.org", "Zulu", .failed(.connection)),
            try Self.row("!e:example.org", "Beta", .inProgress(fraction: 0.5)),
        ]

        // Act
        let overview = SyncPageOverview(activity: .running, conversations: rows)

        // Assert
        #expect(overview.conversations.map(\.name) == ["Zulu", "Beta", "Room 2", "Room 10", "Alpha"])
        #expect(overview.counts == SyncPageOverview.Counts(done: 1, inProgress: 1, notStarted: 2, failed: 1))
        #expect(overview.failedRooms == [try RoomId("!a:example.org")])
    }

    /// The account's share is the mean of its conversations' shares; nothing reads 100% while one conversation is left,
    /// even at 99.9%; every conversation done reads 100%; the window shows its status only while conversations are left
    /// and the sync runs or waits.
    @Test func nothingReadsOneHundredPercentWhileWorkIsLeft() throws {
        // Arrange
        let almost = try Self.row("!a:example.org", "Almost", .inProgress(fraction: 0.999))
        let done = try Self.row("!b:example.org", "Done", .done)
        let half = try Self.row("!c:example.org", "Half", .inProgress(fraction: 0.5))

        // Act
        let nearly = SyncPageOverview(activity: .running, conversations: [almost, done])
        let mixed = SyncPageOverview(activity: .paused(.offline), conversations: [half, done])
        let finished = SyncPageOverview(activity: .complete, conversations: [done])
        let off = SyncPageOverview(activity: .off, conversations: [half])

        // Assert
        #expect(almost.percent == 99)
        #expect(nearly.percent == 99)
        #expect(mixed.percent == 75)
        #expect(finished.percent == 100)
        #expect(nearly.showsWindowStatus && mixed.showsWindowStatus)
        #expect(!finished.showsWindowStatus && !off.showsWindowStatus)
    }

    /// The watch shows each overview the source sends, in order, and passes Try Again for the rooms asked to the source;
    /// an empty Try Again asks nothing.
    @MainActor
    @Test func theWatchFollowsItsSourceAndPassesTryAgainOn() async throws {
        // Arrange
        let room = try RoomId("!a:example.org")
        let first = SyncPageOverview(activity: .running, conversations: [try Self.row(room.rawValue, "One", .failed(.refused))])
        let second = SyncPageOverview(activity: .complete, conversations: [try Self.row(room.rawValue, "One", .done)])
        let source = ScriptedSource(overviews: [first, second])
        let watch = SyncPageWatch(source: source)

        // Act
        await watch.settled()
        watch.retry([room])
        watch.retry([])
        await watch.settled()

        // Assert
        #expect(watch.overview == second)
        #expect(source.retried == [[room]])
    }

    /// A conversation row of its parts.
    private static func row(_ room: String, _ name: String, _ state: SyncPageState) throws -> SyncPageConversation {
        SyncPageConversation(room: try RoomId(room), name: name, messagesOnDevice: 10, estimatedRemaining: nil, state: state)
    }
}

/// A source whose overview moves through its script, one step per read, with one change per later step and then no
/// more changes; it keeps what Try Again asked.
private final class ScriptedSource: SyncPageSource {
    /// The overviews in order.
    let scripted: [SyncPageOverview]
    /// How many overviews were read.
    private let reads = Mutex(0)
    /// How many times the changes were asked for.
    private let followed = Mutex(0)
    /// Every Try Again's rooms.
    private let asked = Mutex<[[RoomId]]>([])

    /// A source of `overviews`.
    init(overviews: [SyncPageOverview]) {
        scripted = overviews
    }

    /// What Try Again asked, in order.
    var retried: [[RoomId]] {
        asked.withLock { $0 }
    }

    /// The next overview of the script, the last one once it is read through.
    func overview() async -> SyncPageOverview? {
        let index = reads.withLock { count -> Int in
            defer { count += 1 }
            return count
        }
        return scripted.indices.contains(index) ? scripted[index] : scripted.last
    }

    /// The first time, one change per later overview and then the end; afterwards nothing more will change.
    func changes() async -> TrackedStream<Void>? {
        let first = followed.withLock { count -> Bool in
            defer { count += 1 }
            return count == 0
        }
        guard first else {
            return nil
        }
        let pair = TrackedStream<Void>.makeStream()
        for _ in scripted.dropFirst() {
            _ = pair.continuation.yield(())
        }
        pair.continuation.finish()
        return pair.stream
    }

    /// Keeps `rooms`.
    func retry(_ rooms: [RoomId]) async {
        asked.withLock { $0.append(rooms) }
    }
}
