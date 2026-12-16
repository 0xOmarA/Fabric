import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricPresentation

/// The Sent tab of the Drafts & sent page: the account's own messages across its rooms, newest first, a thread reply
/// with its root, 50 at a time, grouped by day.
@MainActor
@Suite(.scratchDirectory)
struct SentMessagesTests {
    /// The first room.
    nonisolated static let design = try! RoomId("!design:example.org")
    /// The second room.
    nonisolated static let ops = try! RoomId("!ops:example.org")

    /// The account's messages in both rooms are listed newest first with their rooms; alice's are not, and the account's
    /// thread reply carries its root.
    @Test func ownMessagesAcrossRoomsNewestFirstWithThreadRoots() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$first", in: Self.design, from: PresentationStore.me, body: "first", at: 1_700_000_100_000),
            TestMessage("$alice", in: Self.ops, from: PresentationStore.alice, body: "not mine", at: 1_700_000_200_000),
            TestMessage("$second", in: Self.ops, from: PresentationStore.me, body: "second", at: 1_700_000_300_000),
        ])
        try await store.sync([
            TestMessage(
                "$reply", in: Self.ops, from: PresentationStore.me,
                content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$alice"}}"#, at: 1_700_000_400_000)
        ])
        let frames = TestFrames()
        let sent = Self.model(over: store, frames: frames)

        // Act
        await frames.run { sent.statistics.applications == 1 }
        let output = try Self.output(of: sent)

        // Assert
        #expect(output.items.map(\.id.rawValue) == ["$reply", "$second", "$first"])
        #expect(output.items.map(\.room) == [Self.ops, Self.ops, Self.design])
        #expect(output.items.map(\.root?.rawValue) == ["$alice", nil, nil])
        #expect(output.more == .complete)
        await store.release()
    }

    /// Other senders' history must not turn a read of this account's messages into a scan of every event.
    /// Even one extra SQLite step per unrelated message indicates a scan.
    @Test func sentWorkDoesNotGrowWithOtherSendersHistory() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([TestMessage("$mine", in: Self.design, from: PresentationStore.me, body: "ready", at: 1)])
        func read() async throws -> (events: [EventId], steps: Int64) {
            try await store.readers.read { snapshot throws(StoreFailure) in
                let query = SentMessagesDefinition(own: PresentationStore.own)
                let parameters = SentMessagesParameters(rows: PageRows(clamping: 50), formatter: .current)
                let start = snapshot.statementSteps
                let page = try query.read(parameters, in: snapshot)
                return (page.rows.map(\.event), snapshot.statementSteps - start)
            }.value
        }

        // Act
        let small = try await read()
        let others = (0..<200).map { index in
            TestMessage("$other\(index)", in: Self.design, from: PresentationStore.alice, body: "hello", at: Int64(index + 2))
        }
        try await store.sync(others)
        let large = try await read()
        await store.release()

        // Assert
        #expect(small.events.map(\.rawValue) == ["$mine"])
        #expect(large.events == small.events)
        #expect(large.steps - small.steps < Int64(others.count))
    }

    /// 52 messages: the first read lists the newest 50 and says more follow; the next page lists all 52.
    @Test func pagesOfFifty() async throws {
        // Arrange
        let store = try await Self.store()
        let messages = (0..<52).map { index in
            TestMessage("$m\(index)", in: Self.design, from: PresentationStore.me, body: "message \(index)", at: 1_700_000_000_000 + Int64(index) * 1_000)
        }
        try await store.sync(messages)
        let frames = TestFrames()
        let sent = Self.model(over: store, frames: frames)
        await frames.run { sent.statistics.applications == 1 }
        let first = try Self.output(of: sent)

        // Act
        sent.loadMore()
        await frames.run { sent.statistics.applications == 2 }
        let second = try Self.output(of: sent)

        // Assert
        #expect(first.items.count == 50)
        #expect(first.items.first?.id.rawValue == "$m51")
        #expect(first.more == .available)
        #expect(second.items.count == 52)
        #expect(second.items.last?.id.rawValue == "$m0")
        #expect(second.more == .complete)
        await store.release()
    }

    @Test func cleanReturnsReuseSentAndNewActivityInvalidatesItBeforeShowingAnyRows() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([TestMessage("$first", in: Self.design, from: PresentationStore.me, body: "first", at: 1_700_000_000_000)])
        let frames = TestFrames()
        let sent = Self.model(over: store, frames: frames)
        await frames.run { sent.statistics.applications == 1 }
        let original = sent.statistics.readsStarted

        // Act
        try #require(sent.holdForReopening())
        sent.reopen()
        let clean = try Self.output(of: sent)
        let reused = sent.statistics.readsStarted == original
        try #require(sent.holdForReopening())
        try await store.sync([TestMessage("$second", in: Self.ops, from: PresentationStore.me, body: "second", at: 1_700_000_100_000)])
        let hidden = sent.statistics.readsStarted == original
        sent.reopen()
        let invalid = if case .loading = sent.content { true } else { false }
        await frames.run { sent.statistics.applications == 2 }
        let changed = try Self.output(of: sent)

        // Assert
        #expect(reused && hidden)
        #expect(clean.items.map(\.id.rawValue) == ["$first"])
        #expect(invalid)
        #expect(changed.items.map(\.id.rawValue) == ["$second", "$first"])
        #expect(sent.statistics.readsStarted == original + 1)
        await store.release()
    }

    /// Messages of the same day share one group, in their order; a new day starts a new group.
    @Test func consecutiveMessagesOfOneDayGroupTogether() throws {
        // Arrange
        let today = try DayStamp(year: 2026, month: 12, day: 5)
        let yesterday = try DayStamp(year: 2026, month: 12, day: 4)
        let messages = try [("$a", today), ("$b", today), ("$c", yesterday), ("$d", nil)].map { id, day in
            SentMessage(
                id: try EventId(id), room: Self.design, root: nil, time: ServerInstant(milliseconds: 0), timeText: "", day: day,
                destination: ConversationDestination(room: Self.design, title: .sentence(.unnamed), mark: .room(.open), person: nil, personAvatar: nil),
                event: .notShown)
        }

        // Act
        let days = SentDay.group(messages)

        // Assert
        #expect(days.map(\.day) == [today, yesterday, nil])
        #expect(days.map { $0.messages.map(\.id.rawValue) } == [["$a", "$b"], ["$c"], ["$d"]])
    }

    /// A store with both rooms joined by the account, alice and bob.
    nonisolated static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(design, name: "Design", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.join(ops, name: "Ops", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// The account's sent messages over `store`.
    static func model(over store: PresentationStore, frames: TestFrames) -> SentMessagesModel {
        SentMessagesModel(own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: store.timelineContext(frames: frames).formatter)
    }

    /// The loaded output of `model`.
    static func output(of model: SentMessagesModel) throws -> SentMessagesOutput {
        guard case .loaded(let output) = model.content else {
            throw SentNotLoaded()
        }
        return output
    }
}

/// The model had not loaded.
private struct SentNotLoaded: Error {}
