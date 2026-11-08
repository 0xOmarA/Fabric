import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Observation
import Synchronization
import Testing

@testable import FabricPresentation
@testable import FabricSync

/// When an echo is stamped and when it takes the pending look, on a clock the test steps (DESIGN C40, 3.12.2); where a
/// window ending in a collapsed run dates an echo (C45); and where a thread's view reserves the status line (C48).
@MainActor
@Suite(.scratchDirectory)
struct TranscriptEchoTimeTests {
    /// The room.
    static let room = try! RoomId("!echo-time:example.org")
    /// The instant of the account's message the echoes follow (14 November 2023, 22:15 UTC).
    static let mine: Int64 = 1_700_000_100_000

    /// An echo first found sending at t0 keeps t0 when a read 5 s later finds it sent (not placed yet): it is stamped
    /// once, not at every read. It stays as it is until 2 s have passed on the echo clock, then takes the pending look
    /// without another read; sent, it no longer shows it. An echo first found failed at t0 + 5 s is never stamped.
    @Test func echoKeepsItsFirstStampAndTakesThePendingLookAfterTwoSeconds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "before", at: Self.mine)])
        let start = ServerInstant(milliseconds: Self.mine + 60_000)
        let clock = SteppedEchoClock(start)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([echoes.item("first", .sending, .running)])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .main)

        // Act
        await Self.until(model) { Self.echo("first", in: $0)?.stamp != nil }
        let found = Self.echo("first", in: model.echoes)
        clock.advance(to: start.advanced(by: .milliseconds(1_999)))
        let before = Self.echo("first", in: model.echoes)
        clock.advance(to: start.advanced(by: .seconds(2)))
        await Self.until(model) { Self.echo("first", in: $0)?.pendingLook == .shown }
        clock.advance(to: start.advanced(by: .seconds(5)))
        echoes.set([echoes.item("first", .sent(try EventId("$first")), .finished), echoes.item("failed", .failed(.noAnswer), .failed(.gaveUp))])
        store.feed.publish(CommitRecord(commitSeq: try CommitSeq(900), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: .everything))
        await Self.until(model) { Self.echo("failed", in: $0) != nil }
        let sent = Self.echo("first", in: model.echoes)
        let failed = Self.echo("failed", in: model.echoes)

        // Assert
        #expect(found?.stamp?.instant == start)
        #expect(found?.pendingLook == .notYet)
        #expect(before?.pendingLook == .notYet)
        #expect(sent?.stamp?.instant == start)
        #expect(sent?.pendingLook == .notYet)
        #expect(failed != nil && failed?.stamp == nil)
        await store.release()
    }

    /// A group whose last message is from yesterday, then two joins today (one collapsed run under today's divider): an
    /// echo sent now runs under that divider and gets no second "Today" divider of its own.
    @Test func echoAfterACollapsedRunOfTodayTakesNoSecondDivider() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        let today = Self.mine + 86_400_000
        try await store.sync([
            TestMessage("$yesterday", in: Self.room, from: PresentationStore.alice, body: "see you tomorrow", at: Self.mine),
            Self.join("$join1", user: "@bob:example.org", at: today),
            Self.join("$join2", user: "@carol:example.org", at: today + 1_000),
        ])
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([echoes.item("today", .queued, .waiting)])
        let frames = TestFrames()
        let context = store.timelineContext(frames: frames, echoes: echoes, clock: FixedEchoClock(ServerInstant(milliseconds: today + 60_000)))

        // Act
        let model = TimelineModel(context: context, room: Self.room, thread: .main)
        await frames.run { !model.echoes.isEmpty && model.statistics.applications >= 1 }
        let rows = model.rows
        let dividers = rows.compactMap { row -> DayStamp? in if case .daySeparator(let separator) = row.content { separator.day } else { nil } }

        // Assert
        #expect(rows.contains { if case .collapsedRun = $0.content { true } else { false } })
        #expect(dividers == [try DayStamp(year: 2023, month: 11, day: 14), try DayStamp(year: 2023, month: 11, day: 15)])
        #expect(rows.last?.id == .item(.outgoing(try TransactionId("today"))))
        await store.release()
    }

    /// A thread's view is always the thread's newest replies, so the account's newest reply reserves the status line
    /// there ("Delivered", then its readers), as the newest own message does at the main timeline's live end.
    @Test func threadViewReservesTheStatusLineOnTheNewestOwnReply() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "shall we meet?", at: Self.mine),
            Self.reply("$own", to: "$root", from: PresentationStore.me, at: Self.mine + 1_000),
            Self.reply("$theirs", to: "$root", from: PresentationStore.alice, at: Self.mine + 2_000),
        ])
        try await ServerNoticeThreadTests.append(["$own", "$theirs"], toThreadOf: "$root", in: Self.room, store: store)
        let frames = TestFrames()

        // Act
        let thread = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .thread(root: try EventId("$root")))
        await frames.run { thread.statistics.applications >= 1 }
        let reserved = thread.rows.filter { $0.placement.statusLine == .reserved }.map(\.id)

        // Assert
        #expect(!thread.reachesLiveEnd)
        #expect(reserved == [.item(.event(try EventId("$own")))])
        await store.release()
    }

    /// A thread's view shows the echoes of its own replies after its rows, as the main timeline's live end does: one
    /// on its way and one that failed (so its failure line and fixes have a row), while the main timeline shows neither.
    @Test func threadViewShowsItsRepliesEchoes() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        let root = try EventId("$root")
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "shall we meet?", at: Self.mine),
            Self.reply("$theirs", to: "$root", from: PresentationStore.alice, at: Self.mine + 1_000),
        ])
        try await ServerNoticeThreadTests.append(["$theirs"], toThreadOf: "$root", in: Self.room, store: store)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([
            echoes.item("going", .sending, .running, thread: .thread(root: root)), echoes.item("failed", .failed(.noAnswer), .failed(.gaveUp), thread: .thread(root: root)),
        ])
        let frames = TestFrames()
        let clock = FixedEchoClock(ServerInstant(milliseconds: Self.mine + 60_000))

        // Act
        let thread = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .thread(root: root))
        let main = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .main)
        await frames.run { thread.echoes.count == 2 && thread.statistics.applications >= 1 && main.statistics.applications >= 1 }
        let threadEchoes = thread.rows.compactMap { row -> String? in if case .outgoing(let echo) = row.content { echo.transaction.rawValue } else { nil } }
        let mainEchoes = main.rows.filter { if case .outgoing = $0.content { true } else { false } }

        // Assert
        #expect(!thread.reachesLiveEnd)
        #expect(threadEchoes == ["going", "failed"])
        #expect(mainEchoes.isEmpty)
        await store.release()
    }

    /// The echo of transaction `id` among `rows`.
    static func echo(_ id: String, in rows: [TimelineItem]) -> OutgoingEchoItem? {
        rows.lazy.compactMap { row -> OutgoingEchoItem? in
            if case .outgoing(let echo) = row.content, echo.transaction.rawValue == id { echo } else { nil }
        }.first
    }

    /// Waits on the model's observation until its echoes satisfy `done`.
    static func until(_ model: TimelineModel, _ done: ([TimelineItem]) -> Bool) async {
        while !done(model.echoes) {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.echoes
                } onChange: {
                    resume.resume()
                }
            }
        }
    }

    /// `user` joining the room at `timestamp`.
    static func join(_ id: String, user: String, at timestamp: Int64) -> TestMessage {
        TestMessage(id, in: room, from: try! UserId(user), type: "m.room.member", extra: #","state_key":"\#(user)""#, content: #"{"membership":"join"}"#, at: timestamp)
    }

    /// `sender`'s thread reply to `root`.
    static func reply(_ id: String, to root: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        let content =
            #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}}"#
        return TestMessage(id, in: room, from: sender, content: content, at: timestamp)
    }
}

/// An echo clock the test moves forward; a sleep returns once the clock reaches its instant, or throws when its task
/// is cancelled.
final class SteppedEchoClock: EchoClock {
    /// The instant and the sleepers.
    private let state: Mutex<SteppedClockState>

    /// A clock reading `instant`.
    init(_ instant: ServerInstant) {
        state = Mutex(SteppedClockState(now: instant))
    }

    /// The instant.
    func now() -> ServerInstant {
        state.withLock { $0.now }
    }

    /// Moves the clock to `instant` and wakes the sleepers it reached.
    func advance(to instant: ServerInstant) {
        let woken = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now = instant
            let due = state.sleepers.filter { $0.value.deadline <= instant }
            for key in due.keys {
                state.sleepers[key] = nil
            }
            return due.values.map(\.continuation)
        }
        for continuation in woken {
            continuation.resume()
        }
    }

    /// Returns once the clock reads `instant`.
    func sleep(until instant: ServerInstant) async throws {
        let number = state.withLock { state -> UInt64 in
            state.next &+= 1
            return state.next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = state.withLock { state -> Result<Void, any Error>? in
                    if state.cancelled.remove(number) != nil {
                        return .failure(CancellationError())
                    }
                    if state.now >= instant {
                        return .success(())
                    }
                    state.sleepers[number] = SteppedSleeper(deadline: instant, continuation: continuation)
                    return nil
                }
                if let ready {
                    continuation.resume(with: ready)
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> SteppedSleeper? in
                guard let sleeper = state.sleepers.removeValue(forKey: number) else {
                    state.cancelled.insert(number)
                    return nil
                }
                return sleeper
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}

/// A stepped clock's instant and sleepers.
struct SteppedClockState: Sendable {
    /// The instant.
    var now: ServerInstant
    /// The number of the last sleep.
    var next: UInt64 = 0
    /// The sleepers by number.
    var sleepers: [UInt64: SteppedSleeper] = [:]
    /// Sleeps cancelled before they waited.
    var cancelled: Set<UInt64> = []
}

/// One sleeper of a stepped clock.
struct SteppedSleeper: Sendable {
    /// When it wakes.
    let deadline: ServerInstant
    /// Its continuation.
    let continuation: CheckedContinuation<Void, any Error>
}

/// An outgoing repository stand-in whose items the test sets, each a text message of the room.
final class SteppedEchoes: EchoSource {
    /// The room.
    let room: RoomId
    /// The items.
    private let items = Mutex<[OutgoingItem]>([])

    /// A stand-in for `room` with no items.
    init(room: RoomId) {
        self.room = room
    }

    /// Replaces the items.
    func set(_ items: [OutgoingItem]) {
        self.items.withLock { $0 = items }
    }

    /// A text message of transaction `id` in `phase`, its queue at `queue`, in the main timeline unless `thread` names one.
    func item(_ id: String, _ phase: OutgoingPhase, _ queue: OutgoingQueueState, thread: SendThread = .main) -> OutgoingItem {
        let send = SendRoomEventCommand(
            room: room, transaction: try! TransactionId(id), eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "after"],
            thread: thread)
        return OutgoingItem(submitted: send, phase: phase, queue: queue)
    }

    /// The items, in the room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        return items.withLock { $0 }
    }
}
