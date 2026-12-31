import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The timeline window over a real account store (ES 1.8.5; DC 7.8): rows built from DC's window, relations and
/// gaps; a bounded window that grows and moves; history demands one at a time.
@MainActor
@Suite(.scratchDirectory)
struct TimelineModelWindowTests {
    static let room = try! RoomId("!timeline:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let dayTwo: Int64 = 1_700_006_400_000
    /// A message without `m.mentions` whose HTML pills Carol, as clients before intentional mentions sent one.
    static let legacyPillContent =
        #"{"msgtype":"m.text","body":"Carol","format":"org.matrix.custom.html","formatted_body":"<a href=\"https://matrix.to/#/@carol:example.org\">Carol</a>"}"#

    /// A conversation can have plenty of recent messages even when the last
    /// batch of stored events is almost entirely replies in a side thread.
    @Test func aBurstOfRepliesDoesNotLeaveTheFirstScreenAlmostEmpty() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Proofs", members: [PresentationStore.alice])
        let messages = (0..<32).map { index in
            TestMessage("$main\(index)", in: Self.room, body: "Sample \(index)", at: Self.dayTwo + Int64(index))
        }
        let root = TestMessage("$root", in: Self.room, body: "Which paper?", at: Self.dayTwo + 40)
        let replies = (0..<42).map { index in
            Self.threadReply("$reply\(index)", from: PresentationStore.alice, at: Self.dayTwo + 50 + Int64(index))
        }
        let latest = TestMessage("$latest", in: Self.room, body: "Tomorrow", at: Self.dayTwo + 100)
        try await store.sync(messages + [root] + replies + [latest])
        let context = store.timelineContext(frames: TestFrames())
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let opening = try #require(
            await TimelineModel.prepareOpening(context: context, key: key, at: .liveEnd, visibility: .everything, speculative: false))
        let shown = opening.window.value.items.compactMap { $0.shownEvent?.rawValue }
        #expect(shown.suffix(2) == ["$root", "$latest"])
        #expect(shown.contains("$main16"))
        #expect(!shown.contains { $0.hasPrefix("$reply") })
    }

    @Test func sendingElsewhereKeepsTheDestinationReadyWithoutReusingChangedRows() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Mobile", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$next", in: Self.room, body: "New directions", at: Self.dayTwo)])
        let context = store.timelineContext(frames: TestFrames())
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let page = try #require(await TimelineModel.prepareOpening(
            context: context, key: key, at: .liveEnd, visibility: .everything, speculative: true))
        let other = try RoomId("!field:example.org")
        let generation = try OwnershipGeneration(1)
        store.feed.publish(CommitRecord(
            commitSeq: try CommitSeq(910), generation: generation, origin: .commandImport(.random()),
            changes: DirtySet([.outgoing: [.account, .room(other)]])))
        let model = TimelineModel(context: context, room: Self.room, thread: .main, prepared: page)
        let event = try EventId("$next")
        #expect(model.rows.contains { $0.id == .item(.event(event)) })
        store.feed.publish(CommitRecord(
            commitSeq: try CommitSeq(911), generation: generation, origin: .commandImport(.random()),
            changes: DirtySet([.outgoing: [.room(Self.room)]])))
        #expect(!page.isCurrent)
        await store.release()
    }

    /// The opening and the live view can share a page only across an unchanged snapshot.
    @Test(arguments: [false, true])
    func validatingAnOpeningReadsTheRowsAgainOnlyAfterAWrite(changed: Bool) async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Office", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$before", in: Self.room, body: "At the desk", at: Self.dayTwo)])
        let frames = TestFrames()
        let reader = CountingReader(store.readers)
        let context = store.timelineContext(frames: frames, reader: reader)
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let page = try #require(
            await TimelineModel.prepareOpening(context: context, key: key, at: .liveEnd, visibility: .everything, speculative: false))
        let initial = reader.versionChecks
        if changed {
            try await store.sync([TestMessage("$after", in: Self.room, body: "In a meeting", at: Self.dayTwo + 1)])
        }

        let model = TimelineModel(context: context, room: Self.room, thread: .main, startImmediately: true, prepared: page)
        await frames.run { model.statistics.applications == 1 }
        let checks = reader.versionChecks - initial
        let second = try EventId("$after")
        let showedNew = model.rows.contains { $0.id == .item(.event(second)) }
        try await store.sync([TestMessage("$live", in: Self.room, body: "Back again", at: Self.dayTwo + 2)])
        let live = try EventId("$live")
        await frames.run { model.rows.contains { $0.id == .item(.event(live)) } }
        await store.release()

        #expect(checks == (changed ? 0 : 1))
        #expect(showedNew == changed)
    }

    /// A short conversation can start with its introduction and message already complete, before rowsShown.
    /// A truncated page still needs pagination and must not start with the room's introduction.
    @Test(arguments: [false, true])
    func preparedPageIncludesIntroOnlyAtTheStart(complete: Bool) async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Weekend plans", members: [PresentationStore.alice])
        var events = [TestMessage("$latest", in: Self.room, body: "Hi!", at: Self.dayTwo)]
        if complete {
            events.insert(
                .state("$timeline-create", type: "m.room.create", key: "", in: Self.room, content: #"{"room_version":"11"}"#, at: 1_700_000_000_000),
                at: 0)
        }
        try await store.syncLimited(events, prevBatch: "more")
        let context = store.timelineContext(frames: TestFrames())
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let page = try #require(
            await TimelineModel.prepareOpening(context: context, key: key, at: .readPosition, visibility: .everything, speculative: true))
        let model = TimelineModel(context: context, room: Self.room, thread: .main, anchor: .readPosition, prepared: page)
        let message = try EventId("$latest")
        #expect(model.rows.contains { $0.id == .item(.event(message)) })
        if complete {
            #expect(model.rows.first?.content == .boundary(.roomStart))
            if case .known(let intro)? = model.intro?.state {
                #expect(intro.title == .plain(UserText("Weekend plans")))
            } else {
                Issue.record("The opening would show a blank introduction")
            }
            // A topic or permissions change can affect the introduction even without a timeline event.
            let other = try RoomId("!elsewhere:example.org")
            let generation = try OwnershipGeneration(1)
            store.feed.publish(CommitRecord(
                commitSeq: try CommitSeq(900), generation: generation, origin: .otherProcess, changes: DirtySet([.roomState: [.room(other)]])))
            #expect(page.isCurrent)
            store.feed.publish(CommitRecord(
                commitSeq: try CommitSeq(901), generation: generation, origin: .otherProcess, changes: DirtySet([.roomState: [.room(Self.room)]])))
            #expect(!page.isCurrent)
        } else {
            let needsHistory = if case .gap = model.rows.first?.content { true } else { false }
            #expect(needsHistory)
            #expect(model.intro?.state == .unknown)
        }
        await store.release()
    }

    /// Older stores left an initial gap above the room's creation. Overlapping a stored event via
    /// context gives us precisely that order. A lookalike with another state key cannot prove the start.
    @Test(arguments: ["", "other"])
    func oldGapBeforeCreationDoesNotRequireAnotherPage(stateKey: String) async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Existing", members: [PresentationStore.alice])
        let latest = TestMessage("$latest", in: Self.room, body: "Weekend forecast", at: Self.dayTwo)
        let first = TestMessage.state(
            "$early", type: "m.room.create", key: stateKey, in: Self.room, content: #"{"room_version":"11"}"#, at: 1_700_000_000_000)
        try await store.syncLimited([latest], prevBatch: "earlier")
        try await store.island([first, latest], in: Self.room, focus: "$early", start: "start", end: "end")

        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        if case .loaded(let snapshot) = model.content {
            switch snapshot.value.older {
            case .boundary(.roomStart): #expect(stateKey.isEmpty)
            case .gap: #expect(!stateKey.isEmpty)
            default: Issue.record("Missing history edge")
            }
        } else {
            Issue.record("No loaded timeline")
        }
        await store.release()
    }

    /// Two messages on two days and an edit of the first: under the history-visibility boundary the window shows a
    /// day separator before each day's first message, the first message with the edit's content marked edited, and
    /// no row for the edit itself.
    @Test func windowShowsEditedContentUnderDaySeparatorsAndHidesTheEdit() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Timeline", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$first", in: Self.room, body: "tpyo", at: Self.dayTwo - 3_600_000),
            TestMessage("$second", in: Self.room, body: "next day", at: Self.dayTwo + 3_600_000),
            .edit("$fix", of: "$first", in: Self.room, body: "typo", at: Self.dayTwo + 7_200_000),
        ])
        let frames = TestFrames()

        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let rows = model.rows.filter { if case .gap = $0.content { false } else { true } }
        let ids = rows.map(\.id)
        let first = rows.compactMap { row -> MessageItem? in if case .message(let message) = row.content { message } else { nil } }.first

        #expect(rows.first?.content == .boundary(.visibilityLimit))
        #expect(
            Array(ids.dropFirst()) == [
                .daySeparator(try DayStamp(year: 2023, month: 11, day: 14), before: .event(try EventId("$first"))),
                .item(.event(try EventId("$first"))),
                .daySeparator(try DayStamp(year: 2023, month: 11, day: 15), before: .event(try EventId("$second"))),
                .item(.event(try EventId("$second"))),
            ])
        #expect(first?.header.edit == .edited)
        #expect(first?.document == RichContent.document(plainBody: "typo"))
        #expect(!ids.contains(.item(.event(try EventId("$fix")))))
        await store.release()
    }

    /// A message's item carries the mentions of its shown revision, which an edit of it compares against: an edited
    /// message the edit's `m.new_content` mentions, a message with `m.mentions` exactly those (`room: true` as the
    /// room), and a legacy message without `m.mentions` the pills of its document.
    @Test func messageItemsCarryTheMentionsOfTheirShownRevision() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Mentions", members: [PresentationStore.alice])
        let alice = PresentationStore.alice
        let bob = try UserId("@bob:example.org")
        let carol = try UserId("@carol:example.org")
        try await store.sync([
            TestMessage(
                "$edited", in: Self.room, from: alice,
                content: #"{"msgtype":"m.text","body":"hi Alice","m.mentions":{"user_ids":["\#(alice.rawValue)"]}}"#, at: Self.dayTwo),
            TestMessage(
                "$fix", in: Self.room, from: alice,
                content: #"{"msgtype":"m.text","body":"* hi Alice and Bob","m.mentions":{"user_ids":["@bob:example.org"]},"m.new_content":{"msgtype":"m.text","body":"hi Alice and Bob","m.mentions":{"user_ids":["\#(alice.rawValue)","@bob:example.org","@bob:example.org"]}},"m.relates_to":{"rel_type":"m.replace","event_id":"$edited"}}"#,
                at: Self.dayTwo + 1),
            TestMessage("$room", in: Self.room, from: alice, content: #"{"msgtype":"m.text","body":"everyone","m.mentions":{"room":true}}"#, at: Self.dayTwo + 2),
            TestMessage(
                "$legacy", in: Self.room, from: alice,
                content: Self.legacyPillContent, at: Self.dayTwo + 3),
        ])
        let frames = TestFrames()

        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let mentions = Dictionary(
            uniqueKeysWithValues: model.rows.compactMap { row -> (String, DocumentMentions)? in
                if case .message(let message) = row.content { (message.header.event.rawValue, message.mentions) } else { nil }
            })

        #expect(mentions["$edited"] == DocumentMentions(users: [alice, bob], room: .absent))
        #expect(mentions["$room"] == DocumentMentions(users: [], room: .present))
        #expect(mentions["$legacy"] == DocumentMentions(users: [carol], room: .absent))
        await store.release()
    }

    /// The first message after a pause can read before the display link wakes up. A burst behind
    /// it shares the next read, and rows still only change at a frame.
    @Test func incomingMessagesBeginReadingBeforeTheFirstRefresh() async throws {
        let store = try await PresentationStore.relationsOnly()
        try await store.join(Self.room, name: "Studio", members: [PresentationStore.alice])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 && model.roomCapabilities.statistics.applications == 1 }
        let before = model.statistics
        let first = TestMessage("$first", in: Self.room, body: "Ready?", at: Self.dayTwo)

        try await store.sync([first])
        await frames.nextRequest()

        #expect(model.statistics.readsStarted == before.readsStarted + 1)
        #expect(model.statistics.applications == before.applications)
        for index in 1...5 {
            try await store.sync([TestMessage("$r\(index)", in: Self.room, body: "Print \(index)", at: Self.dayTwo + Int64(index))])
        }
        #expect(model.statistics.readsStarted == before.readsStarted + 1)
        #expect(model.statistics.applications == before.applications)
        let last = try EventId("$r5")
        await frames.run { model.rows.contains { $0.id == .item(.event(last)) } }
        #expect(model.statistics.readsStarted == before.readsStarted + 2)
        #expect(model.statistics.recordsDrained == before.recordsDrained + 6)
        #expect(model.statistics.applications == before.applications + 2)
        await store.release()
    }

    /// Scrolling up through 650 stored messages (one sync commit) first grows the live-end window by pages of 100 up to
    /// 400 rows, then moves it toward older rows, so the window never holds more than 400 rows; each scroll costs
    /// exactly one read and none is thrown away.
    @Test func scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt() async throws {
        let store = try await PresentationStore.relationsOnly()
        try await store.join(Self.room, name: "Long", members: [PresentationStore.alice])
        try await store.sync((0..<650).map { TestMessage("$m\($0)", in: Self.room, body: "message \($0)", at: Self.dayTwo + Int64($0)) })
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        var sizes: [Int] = []

        for step in 1...4 {
            model.loadOlder()
            await frames.run { model.statistics.applications == step + 1 }
            sizes.append(model.windowRows.value)
        }
        let messages = model.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }

        #expect(sizes == [200, 300, 400, 400])
        #expect(messages.count == 400)
        #expect(messages.first == (try EventId("$m150")))
        #expect(messages.last == (try EventId("$m549")))
        #expect(model.anchor != .liveEnd)
        #expect(model.statistics.readsStarted == 5)
        #expect(model.statistics.discardedResults == 0)
        await store.release()
    }

    /// A gap at the top of the window asks DC for history once: a second scroll while the request is in flight asks
    /// nothing more, and the server's "unavailable" answer is shown on the gap.
    @Test func gapAtTheTopAsksForHistoryOnceWhileInFlight() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Gappy", members: [PresentationStore.alice])
        try await store.syncLimited((0..<5).map { TestMessage("$g\($0)", in: Self.room, body: "after the gap \($0)", at: Self.dayTwo + Int64($0)) }, prevBatch: "t1")
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let model = TimelineModel(context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        guard case .gap(let item) = model.rows.first?.content, case .room(let gap) = item.gap else {
            Issue.record("the window does not start with a room gap: \(model.rows.map(\.id))")
            return
        }

        model.loadOlder()
        model.loadOlder()
        let inFlight = model.backward
        await pagination.untilWaiting()
        pagination.releaseAll(with: .unavailable(gap))
        await untilChanged({ model.backward }, from: inFlight)

        #expect(inFlight == .loading(.room(gap)))
        #expect(pagination.demands == [.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(TimelineModel.pageTarget))])
        #expect(model.backward == .unavailable(.room(gap)))
        await store.release()
    }

    /// DC 9.9 "Ignored users": ignoring bob, written as the sync write of `m.ignored_user_list` leaves it (an
    /// `ignored_user` row, `accountData` marked at the account and at the rooms bob is joined to), makes the open
    /// timeline read again without bob's messages and without bob's reaction in the count, still at the live end
    /// although bob sent the newest message; unignoring him shows them again.
    @Test func ignoringASenderHidesTheirMessagesAndReactionsInTheOpenTimeline() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Ignore", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$hello", in: Self.room, body: "hello", at: Self.dayTwo),
            TestMessage("$spam", in: Self.room, from: PresentationStore.bob, body: "spam", at: Self.dayTwo + 1),
            .reaction("$thumb-bob", to: "$hello", key: "👍", in: Self.room, from: PresentationStore.bob, at: Self.dayTwo + 2),
            .reaction("$thumb-me", to: "$hello", key: "👍", in: Self.room, from: PresentationStore.me, at: Self.dayTwo + 3),
            TestMessage("$newest", in: Self.room, from: PresentationStore.bob, body: "more spam", at: Self.dayTwo + 4),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let before = Self.shownMessages(model)
        let marks: [InputKind: Set<DirtyScope>] = [.accountData: [.account, .room(Self.room)]]

        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                IgnoredUserWrite.insert, try txn.intern(PresentationStore.bob), effect: .changes(marks))
        }
        await frames.run { model.statistics.applications == 2 }
        let ignored = Self.shownMessages(model)
        let ignoredEdge = Self.liveEdge(model)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                IgnoredUserWrite.delete, try txn.intern(PresentationStore.bob), effect: .changes(marks))
        }
        await frames.run { model.statistics.applications == 3 }
        let restored = Self.shownMessages(model)

        let all = [
            ShownMessage(event: "$hello", counts: [2]), ShownMessage(event: "$spam", counts: []), ShownMessage(event: "$newest", counts: []),
        ]
        #expect(before == all)
        #expect(ignored == [ShownMessage(event: "$hello", counts: [1])])
        #expect(ignoredEdge == .continuous)
        #expect(restored == all)
        await store.release()
    }

    /// DC 9.9 "Ignored users" in a window focused on an event (a permalink, a search result): bob's stored messages on
    /// both sides of the focused message, one before it and one after, leave the window when he is ignored and come
    /// back when he is unignored.
    @Test func ignoringASenderHidesTheirMessagesOnBothSidesOfAFocusedEvent() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Ignore", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync(Self.alternating(["$a0", "$b1", "$a2", "$focus", "$a4", "$b5", "$a6"]))
        let frames = TestFrames()
        let model = TimelineModel(
            context: store.timelineContext(frames: frames), room: Self.room, thread: .main, anchor: .around(try EventId("$focus")))
        await frames.run { model.statistics.applications == 1 }
        let before = Self.shownMessages(model).map(\.event)

        try await Self.setIgnored(.insert, in: store)
        await frames.run { model.statistics.applications == 2 }
        let ignored = Self.shownMessages(model).map(\.event)
        try await Self.setIgnored(.delete, in: store)
        await frames.run { model.statistics.applications == 3 }
        let restored = Self.shownMessages(model).map(\.event)

        #expect(before == ["$a0", "$b1", "$a2", "$focus", "$a4", "$b5", "$a6"])
        #expect(ignored == ["$a0", "$a2", "$focus", "$a4", "$a6"])
        #expect(restored == before)
        await store.release()
    }

    /// DC 9.9 "Ignored users" in the windows scrolling moves to: a window before the newest row (scrolled toward older
    /// rows) and a window after the oldest row (scrolled back toward newer rows) both leave out bob's stored messages
    /// while he is ignored and show them again when he is unignored.
    @Test func ignoringASenderHidesTheirMessagesInWindowsMovedBeforeAndAfterACursor() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Ignore", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync(Self.alternating(["$a0", "$b1", "$a2", "$b3", "$a4"]))
        let frames = TestFrames()
        let live = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { live.statistics.applications == 1 }
        let cursors: [RowCursorPosition] = if case .loaded(let loaded) = live.content { loaded.value.cursors } else { [] }
        guard case .main(let oldest) = cursors.first, case .main(let newest) = cursors.last else {
            Issue.record("the live window has no main-sequence cursors: \(cursors)")
            return
        }
        let older = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main, anchor: .before(newest))
        let newer = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main, anchor: .after(oldest))
        await frames.run { older.statistics.applications == 1 && newer.statistics.applications == 1 }
        let shownBefore = Self.shownMessages(older).map(\.event)
        let shownAfter = Self.shownMessages(newer).map(\.event)

        try await Self.setIgnored(.insert, in: store)
        await frames.run { older.statistics.applications == 2 && newer.statistics.applications == 2 }
        let ignoredBefore = Self.shownMessages(older).map(\.event)
        let ignoredAfter = Self.shownMessages(newer).map(\.event)
        try await Self.setIgnored(.delete, in: store)
        await frames.run { older.statistics.applications == 3 && newer.statistics.applications == 3 }
        let restoredBefore = Self.shownMessages(older).map(\.event)
        let restoredAfter = Self.shownMessages(newer).map(\.event)

        #expect(shownBefore == ["$a0", "$b1", "$a2", "$b3"])
        #expect(shownAfter == ["$a0", "$b1", "$a2", "$b3", "$a4"])
        #expect(ignoredBefore == ["$a0", "$a2"])
        #expect(ignoredAfter == ["$a0", "$a2", "$a4"])
        #expect(restoredBefore == shownBefore)
        #expect(restoredAfter == shownAfter)
        await store.release()
    }

    /// DC 9.9 "Ignored users" in an open thread: bob's reply between two of alice's leaves the thread's timeline when he
    /// is ignored and comes back when he is unignored. The replies are appended to the thread's order as the sync merge
    /// appends them (`ThreadOrder.appendLive`).
    @Test func ignoringASenderHidesTheirRepliesInTheOpenThread() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Ignore", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "shall we meet?", at: Self.dayTwo),
            Self.threadReply("$t1", from: PresentationStore.alice, at: Self.dayTwo + 1),
            Self.threadReply("$t2", from: PresentationStore.bob, at: Self.dayTwo + 2),
            Self.threadReply("$t3", from: PresentationStore.alice, at: Self.dayTwo + 3),
        ])
        let replies = try ["$t1", "$t2", "$t3"].map { ThreadLiveReply(event: try EventId($0), root: try EventId("$root")) }
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(replies, batch: batch, in: &txn) }
        let frames = TestFrames()
        let thread = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .thread(root: try EventId("$root")))
        await frames.run { thread.statistics.applications == 1 }
        let before = Self.shownMessages(thread).map(\.event)

        try await Self.setIgnored(.insert, in: store)
        await frames.run { thread.statistics.applications == 2 }
        let ignored = Self.shownMessages(thread).map(\.event)
        try await Self.setIgnored(.delete, in: store)
        await frames.run { thread.statistics.applications == 3 }
        let restored = Self.shownMessages(thread).map(\.event)

        #expect(before == ["$t1", "$t2", "$t3"])
        #expect(ignored == ["$t1", "$t3"])
        #expect(restored == before)
        await store.release()
    }

    /// Messages one second apart from `dayTwo`, from bob when the ID starts with `$b`, else from alice.
    private static func alternating(_ ids: [String]) -> [TestMessage] {
        ids.enumerated().map { index, id in
            TestMessage(
                id, in: room, from: id.hasPrefix("$b") ? PresentationStore.bob : PresentationStore.alice, body: id, at: dayTwo + Int64(index) * 1_000)
        }
    }

    /// A reply of `sender` in the thread of `$root`.
    private static func threadReply(_ id: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender,
            content: #"{"msgtype":"m.text","body":"\#(id)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// Ignores or unignores bob as the sync write of `m.ignored_user_list` does: the `ignored_user` row, with
    /// `accountData` marked at the account and at the room bob is joined to.
    private static func setIgnored(_ write: IgnoredUserWrite, in store: PresentationStore) async throws {
        let marks: [InputKind: Set<DirtyScope>] = [.accountData: [.account, .room(room)]]
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(write, try txn.intern(PresentationStore.bob), effect: .changes(marks))
        }
    }

    /// The live end of the model's loaded window.
    private static func liveEdge(_ model: TimelineModel) -> LiveEdgeState? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.value.liveEdge
    }

    /// The message rows of the model's window with their reaction counts.
    private static func shownMessages(_ model: TimelineModel) -> [ShownMessage] {
        model.rows.compactMap { row -> ShownMessage? in
            guard case .message(let message) = row.content else {
                return nil
            }
            return ShownMessage(event: message.header.event.rawValue, counts: message.header.reactions.map(\.count))
        }
    }
}

/// A message row as a test compares it: its event and the count of each reaction group.
private struct ShownMessage: Equatable {
    let event: String
    /// The reaction groups' counts, in order.
    let counts: [Int64]
}

/// Adds or removes one `ignored_user` row, as the sync write of `m.ignored_user_list` does.
private enum IgnoredUserWrite: SyncStatement {
    /// Adds the user.
    case insert
    /// Removes the user.
    case delete

    typealias Bindings = UserNid

    var sql: StaticString {
        switch self {
        case .insert: "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        }
    }
}

