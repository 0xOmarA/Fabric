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
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct TimelineModelWindowTests {
    /// The room.
    static let room = try! RoomId("!timeline:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let dayTwo: Int64 = 1_700_006_400_000
    /// A message without `m.mentions` whose HTML pills Carol, as clients before intentional mentions sent one.
    static let legacyPillContent =
        #"{"msgtype":"m.text","body":"Carol","format":"org.matrix.custom.html","formatted_body":"<a href=\"https://matrix.to/#/@carol:example.org\">Carol</a>"}"#

    /// Two messages on two days and an edit of the first: under the history-visibility boundary the window shows a
    /// day separator before each day's first message, the first message with the edit's content marked edited, and
    /// no row for the edit itself.
    @Test func windowShowsEditedContentUnderDaySeparatorsAndHidesTheEdit() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Timeline", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$first", in: Self.room, body: "tpyo", at: Self.dayTwo - 3_600_000),
            TestMessage("$second", in: Self.room, body: "next day", at: Self.dayTwo + 3_600_000),
            .edit("$fix", of: "$first", in: Self.room, body: "typo", at: Self.dayTwo + 7_200_000),
        ])
        let frames = TestFrames()

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let rows = model.rows.filter { if case .gap = $0.content { false } else { true } }
        let ids = rows.map(\.id)
        let first = rows.compactMap { row -> MessageItem? in if case .message(let message) = row.content { message } else { nil } }.first

        // Assert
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
        // Arrange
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

        // Act
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let mentions = Dictionary(
            uniqueKeysWithValues: model.rows.compactMap { row -> (String, DocumentMentions)? in
                if case .message(let message) = row.content { (message.header.event.rawValue, message.mentions) } else { nil }
            })

        // Assert
        #expect(mentions["$edited"] == DocumentMentions(users: [alice, bob], room: .absent))
        #expect(mentions["$room"] == DocumentMentions(users: [], room: .present))
        #expect(mentions["$legacy"] == DocumentMentions(users: [carol], room: .absent))
        await store.release()
    }

    /// Scrolling up through 650 stored messages first grows the live-end window by pages of 100 up to 400 rows, then
    /// moves it toward older rows, so the window never holds more than 400 rows.
    @Test func scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Long", members: [PresentationStore.alice])
        for batch in 0..<13 {
            try await store.sync(
                (0..<50).map { index in
                    let number = batch * 50 + index
                    return TestMessage("$m\(number)", in: Self.room, body: "message \(number)", at: Self.dayTwo + Int64(number))
                })
        }
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        var sizes: [Int] = []

        // Act
        for step in 1...4 {
            model.loadOlder()
            await frames.run { model.statistics.applications == step + 1 }
            sizes.append(model.windowRows.value)
        }
        let messages = model.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }

        // Assert
        #expect(sizes == [200, 300, 400, 400])
        #expect(messages.count == 400)
        #expect(messages.first == (try EventId("$m150")))
        #expect(messages.last == (try EventId("$m549")))
        #expect(model.anchor != .liveEnd)
        await store.release()
    }

    /// A gap at the top of the window asks DC for history once: a second scroll while the request is in flight asks
    /// nothing more, and the server's "unavailable" answer is shown on the gap.
    @Test func gapAtTheTopAsksForHistoryOnceWhileInFlight() async throws {
        // Arrange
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

        // Act
        model.loadOlder()
        model.loadOlder()
        let inFlight = model.backward
        await pagination.untilWaiting()
        pagination.releaseAll(with: .unavailable(gap))
        await untilChanged({ model.backward }, from: inFlight)

        // Assert
        #expect(inFlight == .loading(.room(gap)))
        #expect(pagination.demands == [.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(30))])
        #expect(model.backward == .unavailable(.room(gap)))
        await store.release()
    }

    /// DC 9.9 "Ignored users": ignoring bob, written as the sync write of `m.ignored_user_list` leaves it (an
    /// `ignored_user` row, `accountData` marked at the account and at the rooms bob is joined to), makes the open
    /// timeline read again without bob's messages and without bob's reaction in the count, still at the live end
    /// although bob sent the newest message; unignoring him shows them again.
    @Test func ignoringASenderHidesTheirMessagesAndReactionsInTheOpenTimeline() async throws {
        // Arrange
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

        // Act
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

        // Assert
        let all = [
            ShownMessage(event: "$hello", counts: [2]), ShownMessage(event: "$spam", counts: []), ShownMessage(event: "$newest", counts: []),
        ]
        #expect(before == all)
        #expect(ignored == [ShownMessage(event: "$hello", counts: [1])])
        #expect(ignoredEdge == .continuous)
        #expect(restored == all)
        await store.release()
    }

    /// The live end of the model's loaded window.
    private static func liveEdge(_ model: TimelineModel) -> LiveEdgeState? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.output.liveEdge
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
    /// The event ID.
    let event: String
    /// The reaction groups' counts, in order.
    let counts: [Int64]
}

/// Adds or removes one `ignored_user` row, as the sync write of `m.ignored_user_list` does.
private enum IgnoredUserWrite: StoreStatement {
    /// Adds the user.
    case insert
    /// Removes the user.
    case delete

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

