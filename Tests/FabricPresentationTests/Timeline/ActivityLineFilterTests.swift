import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation

/// What hidden means in the message list (DESIGN 3.8.8.7), over a real store: a hidden line is gone before the runs
/// fold and the day separators are placed, so a run counts only the lines shown, a hidden line does not split a run,
/// and a day whose every line is hidden has no separator; one's own lines follow the same choices; the old Show Joins and
/// Leaves switch hides exactly what its kinds hide; and a changed choice is one new read of the window.
@MainActor
@Suite(.scratchDirectory)
struct ActivityLineFilterTests {
    /// The room.
    static let room = try! RoomId("!activity:example.org")
    /// One day in milliseconds.
    static let day: Int64 = 86_400_000
    /// The first day's noon.
    static let start: Int64 = 1_700_049_600_000

    /// A member event of `subject` sent by `sender`, with its previous content.
    static func member(_ id: String, subject: String, sender: String? = nil, content: String, previous: String?, at timestamp: Int64) -> TestMessage {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return TestMessage(
            id, in: room, from: try! UserId(sender ?? subject), type: "m.room.member", extra: #","state_key":"\#(subject)""# + unsigned, content: content,
            at: timestamp)
    }

    /// A room with, on the first day, a message, Bob joining, Bob renaming himself, Carol joining and the account renaming
    /// itself, then a message; on the second day only a topic change; on the third day a message.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Activity", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$m1", in: room, body: "morning", at: start),
            member("$j1", subject: "@bob:example.org", content: #"{"membership":"join","displayname":"Bob"}"#, previous: nil, at: start + 1_000),
            member(
                "$p1", subject: "@bob:example.org", content: #"{"membership":"join","displayname":"Bobby"}"#, previous: #"{"membership":"join","displayname":"Bob"}"#,
                at: start + 2_000),
            member("$j2", subject: "@carol:example.org", content: #"{"membership":"join","displayname":"Carol"}"#, previous: nil, at: start + 3_000),
            TestMessage("$m2", in: room, body: "noon", at: start + 4_000),
            member(
                "$own", subject: PresentationStore.me.rawValue, content: #"{"membership":"join","displayname":"Me Myself"}"#,
                previous: #"{"membership":"join","displayname":"Me"}"#, at: start + 5_000),
            TestMessage("$m3", in: room, body: "evening", at: start + 6_000),
            TestMessage("$topic", in: room, from: PresentationStore.alice, type: "m.room.topic", extra: #","state_key":"""#, content: #"{"topic":"Lunch"}"#, at: start + day),
            TestMessage("$m4", in: room, body: "next week", at: start + 2 * day),
        ])
        return store
    }

    /// The rows of the room's list leaving out `visibility`'s kinds.
    static func rows(_ visibility: ActivityLineVisibility, in store: PresentationStore) async -> [TimelineItem] {
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, events: RecordingFetches()), room: room, thread: .main, visibility: visibility)
        await frames.run { model.statistics.applications == 1 }
        return model.rows
    }

    /// The collapsed run of the first day's joins, with the changes it counts.
    static func run(in rows: [TimelineItem]) -> CollapsedRun? {
        rows.lazy.compactMap { row -> CollapsedRun? in if case .collapsedRun(let run) = row.content { run } else { nil } }.first
    }

    /// The day separators, by day.
    static func days(in rows: [TimelineItem]) -> Int {
        rows.filter { if case .daySeparator = $0.content { true } else { false } }.count
    }

    /// Name and picture changes hidden: the joins around Bob's rename stay one run, which counts the two joins only and
    /// no hidden event; with every kind shown the run counts all three.
    @Test func aHiddenLineNeitherCountsInNorSplitsARun() async throws {
        // Arrange
        let store = try await Self.store()

        // Act
        let shown = await Self.rows(.everything, in: store)
        let hidden = await Self.rows(ActivityLineVisibility(hidden: [.profileChanges]), in: store)
        await store.release()

        // Assert
        #expect(Self.run(in: shown)?.changes.count == 3)
        #expect(Self.run(in: hidden)?.changes.count == 2)
        #expect(Self.run(in: hidden)?.hiddenEvents == 0)
        #expect(hidden.filter { if case .collapsedRun = $0.content { true } else { false } }.count == 1)
    }

    /// Conversation changes hidden: the second day held only the topic change, so it has no day separator and no row.
    @Test func aDayOfOnlyHiddenLinesHasNoSeparator() async throws {
        // Arrange
        let store = try await Self.store()

        // Act
        let shown = await Self.rows(.everything, in: store)
        let hidden = await Self.rows(ActivityLineVisibility(hidden: [.conversationChanges]), in: store)
        await store.release()

        // Assert
        #expect(Self.days(in: shown) == 3)
        #expect(Self.days(in: hidden) == 2)
        #expect(!hidden.contains { $0.id == .item(.event(try! EventId("$topic"))) })
    }

    /// The account's join, leave and profile change each follow their own kind's choice.
    @Test func ownLinesFollowTheirActivityChoices() async throws {
        // Arrange
        let store = try await Self.store()
        let me = PresentationStore.me.rawValue
        let after = Self.start + 2 * Self.day
        try await store.sync([
            Self.member("$own-leave", subject: me, content: #"{"membership":"leave"}"#, previous: #"{"membership":"join"}"#, at: after + 1_000),
            TestMessage("$between", in: Self.room, body: "between memberships", at: after + 2_000),
            Self.member("$own-join", subject: me, content: #"{"membership":"join"}"#, previous: #"{"membership":"leave"}"#, at: after + 3_000),
        ])
        let join = TimelineRowID.item(.event(try EventId("$own-join")))
        let leave = TimelineRowID.item(.event(try EventId("$own-leave")))
        let profile = TimelineRowID.item(.event(try EventId("$own")))

        // Act
        let joinsHidden = await Self.rows(ActivityLineVisibility(hidden: [.joinsAndLeaves]), in: store).map(\.id)
        let profilesHidden = await Self.rows(ActivityLineVisibility(hidden: [.profileChanges]), in: store).map(\.id)
        await store.release()

        // Assert
        #expect(!joinsHidden.contains(join))
        #expect(!joinsHidden.contains(leave))
        #expect(joinsHidden.contains(profile))
        #expect(profilesHidden.contains(join))
        #expect(profilesHidden.contains(leave))
        #expect(!profilesHidden.contains(profile))
    }

    /// The old switch's two cases through the new value: on (`folded`) is `.everything`, the run of three; off (`hidden`)
    /// left out every folding membership line and so is `.joinsAndLeavesOff`: no run and no join or rename row, the
    /// messages and the topic stay.
    @Test func theOldSwitchHidesWhatItsKindsHide() async throws {
        // Arrange
        let store = try await Self.store()
        let membershipLines = ["$j1", "$p1", "$j2"].map { TimelineRowID.item(.event(try! EventId($0))) }

        // Act
        let on = await Self.rows(.everything, in: store)
        let off = await Self.rows(.joinsAndLeavesOff, in: store)
        await store.release()

        // Assert
        #expect(Self.run(in: on)?.changes.count == 3)
        #expect(Self.run(in: off) == nil)
        #expect(!off.contains { membershipLines.contains($0.id) })
        #expect(on.count - off.count == 2)
        #expect(!off.contains { $0.id == .item(.event(try! EventId("$own"))) })
    }

    /// A changed choice is one new read of the window: `showActivity` with a new visibility applies once and the rows
    /// follow; the same visibility again reads nothing.
    @Test func aChangedChoiceIsOneNewRead() async throws {
        // Arrange
        let store = try await Self.store()
        let probe = await TimelineProbe.open(store, room: Self.room)
        let applied = probe.model.statistics.applications

        // Act
        probe.model.showActivity(ActivityLineVisibility(hidden: [.joinsAndLeaves, .profileChanges]))
        await probe.nextWindow()
        let afterChange = probe.model.statistics.applications
        let rows = probe.rows
        probe.model.showActivity(ActivityLineVisibility(hidden: [.joinsAndLeaves, .profileChanges]))
        let afterSame = probe.model.statistics.applications
        await store.release()

        // Assert
        #expect(afterChange == applied + 1)
        #expect(afterSame == afterChange)
        #expect(Self.run(in: rows) == nil)
    }

    /// A room whose message the account read last is followed by Bob's and Carol's joins, then, when `ownReaction`, the
    /// account's own reaction to that message, and, when `laterMessage`, a message from Alice.
    static func leftOutStore(ownReaction: Bool = false, laterMessage: Bool = false) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Activity", members: [PresentationStore.alice])
        var events = [
            TestMessage("$m1", in: room, body: "morning", at: start),
            TestMessage("$m2", in: room, body: "noon", at: start + 1_000),
            member("$j1", subject: "@bob:example.org", content: #"{"membership":"join","displayname":"Bob"}"#, previous: nil, at: start + 2_000),
            member("$j2", subject: "@carol:example.org", content: #"{"membership":"join","displayname":"Carol"}"#, previous: nil, at: start + 3_000),
        ]
        if ownReaction {
            events.append(
                TestMessage(
                    "$r1", in: room, from: PresentationStore.me, type: "m.reaction", extra: "",
                    content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m2","key":"👍"}}"#, at: start + 4_000))
        }
        if laterMessage {
            events.append(TestMessage("$m3", in: room, body: "evening", at: start + 5_000))
        }
        try await store.sync(events)
        try await store.receipt(room, from: PresentationStore.me, at: "$m2")
        try await store.fullyRead(room, at: "$m2")
        return store
    }

    /// The room's list leaving out `visibility`'s kinds, as its model's window built it.
    static func output(_ visibility: ActivityLineVisibility, in store: PresentationStore) async -> TimelineOutput? {
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames, events: RecordingFetches()), room: room, thread: .main, visibility: visibility)
        await frames.run { model.statistics.applications == 1 }
        switch model.content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): return loaded.output
        case .loading, .failed: return nil
        }
    }

    /// Joins hidden after the message the account read last: the New line does not show for lines nobody sees, and the
    /// window names the newest of them, which a read up to the last row reads too; shown, the joins are a folded line
    /// and nothing is left out; with a message from Alice after the hidden joins, the New line shows above it, which
    /// proves the read position reaches the list.
    @Test func linesLeftOutAfterTheLastRowHoldNoNewLineAndAreNamedForTheRead() async throws {
        // Arrange
        let store = try await Self.leftOutStore()
        let answered = try await Self.leftOutStore(laterMessage: true)

        // Act
        let hidden = await Self.output(ActivityLineVisibility(hidden: [.joinsAndLeaves]), in: store)
        let shown = await Self.output(.everything, in: store)
        let hiddenThenAnswered = await Self.output(ActivityLineVisibility(hidden: [.joinsAndLeaves]), in: answered)
        await store.release()
        await answered.release()

        // Assert
        let hiddenRows = try #require(hidden).items
        #expect(!hiddenRows.contains { $0.id == .readMarker }, "\(hiddenRows.map(\.id))")
        #expect(hiddenRows.last?.id == .item(.event(try EventId("$m2"))))
        #expect(hidden?.newestLeftOutEvent == (try EventId("$j2")))
        #expect(try #require(shown).items.contains { if case .collapsedRun = $0.content { true } else { false } })
        #expect(shown?.newestLeftOutEvent == nil)
        let answeredRows = try #require(hiddenThenAnswered).items.map(\.id)
        let read = try #require(answeredRows.firstIndex(of: .item(.event(try EventId("$m2")))))
        #expect(answeredRows.dropFirst(read + 1).first == .readMarker, "\(answeredRows)")
        #expect(hiddenThenAnswered?.newestLeftOutEvent == nil)
    }

    /// The account's own reaction after the hidden joins is left out too (the classifier hides reactions), but the
    /// account has read its own events: the newest left out from someone else is still Carol's join.
    @Test func theAccountsOwnLeftOutEventIsNotTheOneNamed() async throws {
        // Arrange
        let store = try await Self.leftOutStore(ownReaction: true)

        // Act
        let hidden = await Self.output(ActivityLineVisibility(hidden: [.joinsAndLeaves]), in: store)
        await store.release()

        // Assert
        #expect(hidden?.newestLeftOutEvent == (try EventId("$j2")))
    }
}
