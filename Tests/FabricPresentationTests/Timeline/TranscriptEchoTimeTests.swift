import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Observation
import Synchronization
import Testing

@testable import FabricPresentation
@testable import FabricSync

/// When an echo is stamped and when it takes the pending look, on a clock the test steps (DESIGN C40, 3.12.2); where a
/// window ending in a collapsed run dates an echo (C45); and whose receipts a thread's view reads for its Seen by rows.
@MainActor
@Suite(.scratchDirectory)
struct TranscriptEchoTimeTests {
    static let room = try! RoomId("!echo-time:example.org")
    /// The instant of the account's message the echoes follow (14 November 2023, 22:15 UTC).
    static let mine: Int64 = 1_700_000_100_000

    /// An echo first found sending at t0 keeps t0 when a read 5 s later finds it sent (not placed yet): it is stamped
    /// once, not at every read. It stays as it is until 2 s have passed on the echo clock, then takes the pending look
    /// without another read; sent, it no longer shows it. An echo first found failed at t0 + 5 s takes that time, so its
    /// name row shows one (C40's `nameRowTimeIsAlwaysShown`).
    @Test func echoKeepsItsFirstStampAndTakesThePendingLookAfterTwoSeconds() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "before", at: Self.mine)])
        let start = ServerInstant(milliseconds: Self.mine + 60_000)
        let clock = SteppedEchoClock(start)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([echoes.item("first", .sending, .running)])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .main)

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

        #expect(found?.stamp?.instant == start)
        #expect(found?.pendingLook == .notYet)
        #expect(before?.pendingLook == .notYet)
        #expect(sent?.stamp?.instant == start)
        #expect(sent?.pendingLook == .notYet)
        #expect(failed?.stamp?.instant == start.advanced(by: .seconds(5)))
        await store.release()
    }

    @Test func reopeningAnOlderSendKeepsItsAgeAndNeverDisplaysAFutureTime() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        let now = ServerInstant(milliseconds: Self.mine)
        let clock = SettableEchoClock(now)
        let echoes = SteppedEchoes(room: Self.room)
        var pending = echoes.item("old", .sending, .running)
        pending.submittedAt = now.advanced(by: .seconds(-90))
        var ahead = echoes.item("ahead", .queued, .waiting)
        ahead.submittedAt = now.advanced(by: .seconds(60))
        echoes.set([pending, ahead])
        let context = store.timelineContext(frames: TestFrames(), echoes: echoes, clock: clock)
        let model = TimelineModel(context: context, room: Self.room, thread: .main)
        await Self.until(model) { $0.count == 2 }
        let old = Self.echo("old", in: model.echoes)
        let future = Self.echo("ahead", in: model.echoes)
        #expect(old?.pendingLook == .shown && old?.stamp?.instant == pending.submittedAt)
        #expect(future?.pendingLook == .notYet && future?.stamp?.instant == now)
        await Self.untilSleeping(clock, count: 1)
        let sleeps = clock.sleeps
        clock.set(by: .seconds(-3_600))
        clock.pass(.seconds(2))
        await Self.until(model, orNextSleepOf: clock, after: sleeps) { Self.echo("ahead", in: $0)?.pendingLook == .shown }
        #expect(Self.echo("old", in: model.echoes)?.stamp?.instant == now.advanced(by: .seconds(-3_690)))
        await store.release()
    }

    @Test(arguments: [false, true])
    func firstDrawHasOnlyCurrentPendingSendsForThisTimeline(accountWide: Bool) async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, body: "before", at: Self.mine)])
        let now = ServerInstant(milliseconds: Self.mine + 60_000)
        let echoes = SteppedEchoes(room: Self.room)
        var text = echoes.item("text", .sending, .running)
        var reply = echoes.item("reply", .queued, .waiting, thread: .thread(root: try EventId("$mine")))
        text.submittedAt = now.advanced(by: .seconds(-4))
        reply.submittedAt = text.submittedAt
        echoes.set([text, reply])
        let context = store.timelineContext(frames: TestFrames(), echoes: echoes, clock: FixedEchoClock(now))
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let page = try #require(await TimelineModel.prepareOpening(
            context: context, key: key, at: .liveEnd, visibility: .everything, speculative: false, includingPending: true))
        let showing = TimelineModel(context: context, room: Self.room, thread: .main, prepared: page)
        #expect(showing.echoes.count == 1)
        #expect(Self.echo("text", in: showing.echoes)?.pendingLook == .shown)
        echoes.set([])
        store.feed.publish(CommitRecord(
            commitSeq: try CommitSeq(910), generation: try OwnershipGeneration(1), origin: .otherProcess,
            changes: DirtySet([.outgoing: [accountWide ? .account : .room(Self.room)]])))
        #expect(!page.isCurrent)
        let reopened = TimelineModel(context: context, room: Self.room, thread: .main, prepared: page)
        #expect(reopened.echoes.isEmpty)
        await Self.until(showing) { $0.isEmpty }
        await store.release()
    }

    @Test func aRefusedEditShowsItsOwnRecoverableTextAheadOfWaitingMessages() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Proof copies", members: [PresentationStore.alice])
        let echoes = SteppedEchoes(room: Self.room)
        let sent = try EventId("$accepted")
        let edit = SendRoomEventCommand(
            room: Self.room, transaction: try TransactionId("edit"), eventType: try EventType("m.room.message"),
            content: ["msgtype": "m.text", "body": "* revised", "m.new_content": ["msgtype": "m.text", "body": "revised"]],
            kind: .edit, target: .event(sent))
        echoes.set([
            echoes.item("original", .sent(sent), .finished),
            OutgoingItem(submitted: edit, phase: .blocked(.contentTooLarge(bytes: 70_000)), queue: .failed(.gaveUp)),
            echoes.item("next", .queued, .behindNotSent),
        ])
        let model = TimelineModel(context: store.timelineContext(frames: TestFrames(), echoes: echoes), room: Self.room, thread: .main)
        await Self.until(model) { Self.echo("next", in: $0) != nil }
        #expect(Self.transactions(in: model.echoes) == ["original", "edit", "next"])
        #expect(Self.echo("original", in: model.echoes)?.body == UserText("after"))
        #expect(Self.echo("edit", in: model.echoes)?.body == UserText("revised"))
        #expect(Self.echo("edit", in: model.echoes)?.stamp == nil)
        await store.release()
    }

    /// Echoes a timeline first finds already sent, blocked or failed (sent before it opened) are stamped with the time
    /// it first showed them, as echoes on their way are, so each starts its run with a time in its name row (C40's
    /// `nameRowTimeIsAlwaysShown`).
    @Test func echoFirstFoundSentBlockedOrFailedIsStamped() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "before", at: Self.mine)])
        let start = ServerInstant(milliseconds: Self.mine + 60_000)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([
            echoes.item("sent", .sent(try EventId("$sent")), .finished), echoes.item("blocked", .blocked(.trustPolicy), .waiting),
            echoes.item("failed", .failed(.noAnswer), .failed(.gaveUp)),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: FixedEchoClock(start)), room: Self.room, thread: .main)

        await Self.until(model) { $0.count == 3 }
        let stamps = ["sent", "blocked", "failed"].map { Self.echo($0, in: model.echoes)?.stamp }

        #expect(stamps.map { $0?.instant } == [start, start, start])
        #expect(stamps.allSatisfy { $0?.time.isEmpty == false })
        await store.release()
    }

    /// The Mac's clock is set back an hour half a second after an echo was first shown: the echo's stamp follows the
    /// clock (the moment it was shown, on the clock as it is set now), and it takes the pending look once 2 s of real
    /// time have passed, not an hour later. The wait ends when the model shows the look or goes back to sleep for a
    /// later one, so a model that would wait the hour fails here rather than parking the test.
    @Test func echoStampAndPendingLookFollowTheClockBeingSet() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$mine", in: Self.room, from: PresentationStore.me, body: "before", at: Self.mine)])
        let start = ServerInstant(milliseconds: Self.mine + 60_000)
        let clock = SettableEchoClock(start)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([echoes.item("first", .sending, .running)])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .main)
        await Self.until(model) { Self.echo("first", in: $0)?.stamp != nil }

        await Self.untilSleeping(clock, count: 1)

        let sleeps = clock.sleeps
        clock.pass(.milliseconds(500))
        clock.set(by: .seconds(-3_600))
        clock.pass(.milliseconds(1_500))
        await Self.until(model, orNextSleepOf: clock, after: sleeps) { Self.echo("first", in: $0)?.pendingLook == .shown }
        let shown = Self.echo("first", in: model.echoes)

        #expect(shown?.pendingLook == .shown)
        #expect(shown?.stamp?.instant == start.advanced(by: .seconds(-3_600)))
        await store.release()
    }

    /// A group whose last message is from yesterday, then two joins today (one collapsed run under today's divider): an
    /// echo sent now runs under that divider and gets no second "Today" divider of its own.
    @Test func echoAfterACollapsedRunOfTodayTakesNoSecondDivider() async throws {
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

        let model = TimelineModel(context: context, room: Self.room, thread: .main)
        await frames.run { !model.echoes.isEmpty && model.statistics.applications >= 1 }
        let rows = model.rows
        let dividers = rows.compactMap { row -> DayStamp? in if case .daySeparator(let separator) = row.content { separator.day } else { nil } }

        #expect(rows.contains { if case .collapsedRun = $0.content { true } else { false } })
        #expect(dividers == [try DayStamp(year: 2023, month: 11, day: 14), try DayStamp(year: 2023, month: 11, day: 15)])
        #expect(rows.last?.id == .item(.outgoing(try TransactionId("today"))))
        await store.release()
    }

    /// A thread's view reads who has seen a message from the thread's receipts (`receipts.md` threaded receipts): the
    /// account's reply counts Alice's receipt of the thread and not Bob's `main` one, which never marks a thread reply
    /// read; the thread's root, a main-timeline event, counts Bob's `main` receipt and not Alice's of the thread. A
    /// message the store does not hold cannot say.
    @Test func threadViewReadsTheThreadsReceiptsAndTheRootTheMainOnes() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "shall we meet?", at: Self.mine),
            Self.reply("$own", to: "$root", from: PresentationStore.me, at: Self.mine + 1_000),
            Self.reply("$theirs", to: "$root", from: PresentationStore.alice, at: Self.mine + 2_000),
        ])
        try await ServerNoticeThreadTests.append(["$own", "$theirs"], toThreadOf: "$root", in: Self.room, store: store)
        try await store.receipt(Self.room, from: PresentationStore.alice, at: "$theirs", thread: "$root")
        try await store.receipt(Self.room, from: PresentationStore.bob, at: "$theirs", thread: "main")
        let thread = TimelineModel(context: store.timelineContext(frames: TestFrames()), room: Self.room, thread: .thread(root: try EventId("$root")))

        let reply = await thread.readers(of: try EventId("$own"))
        let root = await thread.readers(of: try EventId("$root"))
        let missing = await thread.readers(of: try EventId("$nowhere"))

        #expect(Self.users(reply) == [PresentationStore.alice])
        #expect(Self.users(root) == [PresentationStore.bob])
        #expect(missing == .unknown)
        await store.release()
    }

    /// A thread's view, always the thread's newest replies, shows the account's reply on its way after them, as the
    /// conversation shows a message on its way at its live end; the conversation leaves the thread's reply out.
    @Test func threadViewShowsItsReplyOnItsWay() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "shall we meet?", at: Self.mine),
            Self.reply("$theirs", to: "$root", from: PresentationStore.alice, at: Self.mine + 1_000),
        ])
        try await ServerNoticeThreadTests.append(["$theirs"], toThreadOf: "$root", in: Self.room, store: store)
        let echoes = ThreadReplyEcho(room: Self.room, root: try EventId("$root"))
        let frames = TestFrames()
        let thread = TimelineModel(
            context: store.timelineContext(frames: frames, echoes: echoes), room: Self.room, thread: .thread(root: try EventId("$root")))
        let main = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes), room: Self.room, thread: .main)

        await frames.run { thread.statistics.applications >= 1 && main.statistics.applications >= 1 && !thread.echoes.isEmpty }
        let reply = TimelineRowID.item(.outgoing(echoes.transaction))

        #expect(!thread.reachesLiveEnd)
        #expect(thread.rows.last?.id == reply)
        #expect(!main.rows.contains { $0.id == reply })
        await store.release()
    }

    /// A thread's view shows the echoes of its own replies after its rows, as the main timeline's live end does: one
    /// on its way and one that failed (so its failure line and fixes have a row), while the main timeline shows neither.
    @Test func threadViewShowsItsRepliesEchoes() async throws {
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

        let thread = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .thread(root: root))
        let main = TimelineModel(context: store.timelineContext(frames: frames, echoes: echoes, clock: clock), room: Self.room, thread: .main)
        await frames.run { thread.echoes.count == 2 && thread.statistics.applications >= 1 && main.statistics.applications >= 1 }
        let threadEchoes = thread.rows.compactMap { row -> String? in if case .outgoing(let echo) = row.content { echo.transaction.rawValue } else { nil } }
        let mainEchoes = main.rows.filter { if case .outgoing = $0.content { true } else { false } }

        #expect(!thread.reachesLiveEnd)
        #expect(threadEchoes == ["going", "failed"])
        #expect(mainEchoes.isEmpty)
        await store.release()
    }

    /// While the thread's read fails and its view keeps the last rows it read, its reply that failed to send keeps its
    /// row after them, so its failure line and fixes stay.
    @Test func failedReplyStaysWhileTheThreadsReadFails() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Echo time", members: [PresentationStore.alice])
        let root = try EventId("$root")
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "shall we meet?", at: Self.mine),
            Self.reply("$theirs", to: "$root", from: PresentationStore.alice, at: Self.mine + 1_000),
        ])
        try await ServerNoticeThreadTests.append(["$theirs"], toThreadOf: "$root", in: Self.room, store: store)
        let echoes = SteppedEchoes(room: Self.room)
        echoes.set([echoes.item("failed", .failed(.noAnswer), .failed(.gaveUp), thread: .thread(root: root))])
        let reader = CountingReader(store.readers)
        let frames = TestFrames()
        let clock = FixedEchoClock(ServerInstant(milliseconds: Self.mine + 60_000))
        let thread = TimelineModel(
            context: store.timelineContext(frames: frames, reader: reader, echoes: echoes, clock: clock), room: Self.room, thread: .thread(root: root))
        await frames.run { thread.echoes.count == 1 && thread.statistics.applications >= 1 }
        let before = Self.transactions(in: thread.rows)

        reader.failing(true)
        store.feed.publish(CommitRecord(commitSeq: try CommitSeq(900), generation: try OwnershipGeneration(1), origin: .otherProcess, changes: .everything))
        await frames.run {
            switch thread.content {
            case .failed, .failedKeeping: true
            case .loading, .loaded: false
            }
        }
        let failing = thread.content
        let during = Self.transactions(in: thread.rows)
        let kept = thread.rows.contains { $0.id == .item(.event(try! EventId("$theirs"))) }

        #expect(before == ["failed"])
        if case .failedKeeping = failing {} else {
            Issue.record("the thread's view does not keep its rows while its read fails")
        }
        #expect(kept)
        #expect(during == ["failed"])
        await store.release()
    }

    /// The transactions of the echo rows among `rows`, in order.
    static func transactions(in rows: [TimelineItem]) -> [String] {
        rows.compactMap { row -> String? in if case .outgoing(let echo) = row.content { echo.transaction.rawValue } else { nil } }
    }

    /// The users of `seen`, in order; nil when it cannot say.
    static func users(_ seen: SeenBy) -> [UserId]? {
        guard case .readers(let readers) = seen else {
            return nil
        }
        return readers.map(\.reader.user)
    }

    /// The echo of transaction `id` among `rows`.
    static func echo(_ id: String, in rows: [TimelineItem]) -> OutgoingEchoItem? {
        rows.lazy.compactMap { row -> OutgoingEchoItem? in
            if case .outgoing(let echo) = row.content, echo.transaction.rawValue == id { echo } else { nil }
        }.first
    }

    /// Waits on the model's observation until its echoes satisfy `done`, or until the model sleeps on `clock` again (its
    /// sleep count passes `sleeps`), so a model that will not change its echoes before a later wake ends the wait too.
    static func until(_ model: TimelineModel, orNextSleepOf clock: SettableEchoClock, after sleeps: Int, _ done: ([TimelineItem]) -> Bool) async {
        while !done(model.echoes), clock.sleeps <= sleeps {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                let once = Mutex(Optional(resume))
                let fire: @Sendable () -> Void = { once.withLock { $0.take() }?.resume() }
                clock.onSleep = fire
                withObservationTracking {
                    _ = model.echoes
                } onChange: {
                    fire()
                }
            }
            clock.onSleep = nil
        }
    }

    /// Waits until `clock` was asked for `count` sleeps (the model's wake for the pending look started waiting).
    static func untilSleeping(_ clock: SettableEchoClock, count: Int) async {
        while clock.sleeps < count {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                let once = Mutex(Optional(resume))
                clock.onSleep = { once.withLock { $0.take() }?.resume() }
            }
            clock.onSleep = nil
        }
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

    nonisolated func now() -> ServerInstant {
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

/// An echo clock like the running app's (`WallEchoClock`): a wall clock the test can set, beside a steady count only real
/// time moves (`pass`); a sleep for a wall instant waits for the steady count to cover the distance left when it
/// started, as the app's waits run on the continuous clock.
final class SettableEchoClock: EchoClock {
    /// The wall time, the steady count and the sleepers by steady deadline.
    private let state: Mutex<SettableClockState>
    /// The steady count's origin: a manual clock's instant, never the real one.
    private let origin = ManualTimeSource().timeSource.continuousNow

    /// A clock reading `instant`, its steady count at zero.
    init(_ instant: ServerInstant) {
        state = Mutex(SettableClockState(wall: instant))
    }

    /// The wall time.
    nonisolated func now() -> ServerInstant {
        state.withLock { $0.wall }
    }

    /// The wall time and the steady instant.
    func reading() -> EchoClockReading {
        state.withLock { EchoClockReading(wall: $0.wall, steady: origin.advanced(by: $0.steady)) }
    }

    /// The wall time now less the steady time passed since `reading`.
    func wallTime(of reading: EchoClockReading) -> ServerInstant {
        state.withLock { state in
            guard let steady = reading.steady else {
                return reading.wall
            }
            return state.wall.advanced(by: .zero - steady.duration(to: origin.advanced(by: state.steady)))
        }
    }

    /// How many sleeps were asked for so far.
    var sleeps: Int {
        state.withLock { Int($0.next) }
    }

    /// Called when a sleep starts waiting (tests wait on it).
    var onSleep: (@Sendable () -> Void)? {
        get { state.withLock { $0.onSleep } }
        set { state.withLock { $0.onSleep = newValue } }
    }

    /// Sets the wall clock by `offset`, the steady count unmoved (the user setting the Mac's clock).
    func set(by offset: Duration) {
        state.withLock { $0.wall = $0.wall.advanced(by: offset) }
    }

    /// Lets `duration` of real time pass: both clocks move, and the sleepers whose steady deadline it reaches wake.
    func pass(_ duration: Duration) {
        let woken = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.wall = state.wall.advanced(by: duration)
            state.steady += duration
            let due = state.sleepers.filter { $0.value.deadline <= state.steady }
            for key in due.keys {
                state.sleepers[key] = nil
            }
            return due.values.map(\.continuation)
        }
        for continuation in woken {
            continuation.resume()
        }
    }

    /// Waits for the steady count to cover the wall distance to `instant` left now.
    func sleep(until instant: ServerInstant) async throws {
        let (number, deadline, told) = state.withLock { state -> (UInt64, Duration, (@Sendable () -> Void)?) in
            state.next &+= 1
            return (state.next, state.steady + max(.zero, state.wall.duration(to: instant)), state.onSleep)
        }
        told?()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = state.withLock { state -> Bool in
                    if state.steady >= deadline {
                        return true
                    }
                    state.sleepers[number] = SettableSleeper(deadline: deadline, continuation: continuation)
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: number) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}

/// A settable clock's wall time, steady count and sleepers.
struct SettableClockState: Sendable {
    /// The wall time.
    var wall: ServerInstant
    /// The steady count since the clock was made.
    var steady: Duration = .zero
    /// The number of the last sleep.
    var next: UInt64 = 0
    var sleepers: [UInt64: SettableSleeper] = [:]
    /// Called when a sleep starts waiting.
    var onSleep: (@Sendable () -> Void)?
}

/// One sleeper of a settable clock.
struct SettableSleeper: Sendable {
    /// The steady count it wakes at.
    let deadline: Duration
    let continuation: CheckedContinuation<Void, any Error>
}

/// A stepped clock's instant and sleepers.
struct SteppedClockState: Sendable {
    var now: ServerInstant
    /// The number of the last sleep.
    var next: UInt64 = 0
    var sleepers: [UInt64: SteppedSleeper] = [:]
    /// Sleeps cancelled before they waited.
    var cancelled: Set<UInt64> = []
}

/// One sleeper of a stepped clock.
struct SteppedSleeper: Sendable {
    /// When it wakes.
    let deadline: ServerInstant
    let continuation: CheckedContinuation<Void, any Error>
}

/// An outgoing repository stand-in whose items the test sets, each a text message of the room.
final class SteppedEchoes: EchoSource {
    let room: RoomId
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

/// One reply of the account on its way in a thread of one room.
struct ThreadReplyEcho: EchoSource {
    let room: RoomId
    let root: EventId
    let transaction = try! TransactionId("thread-echo")

    /// The reply, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        let send = SendRoomEventCommand(
            room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "in thread"],
            thread: .thread(root: root))
        return [OutgoingItem(submitted: send, source: .submitted)]
    }
}
