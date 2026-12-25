import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The replies bar's repliers (DESIGN.md C53, Slack's facepile): a thread root's row carries up to three repliers, the one
/// who replied last first, each once, and the day and time of the latest reply; a blocked sender's replies are left out,
/// as the count leaves them out (DC 9.9).
@MainActor
@Suite(.scratchDirectory)
struct ThreadRepliersTests {
    nonisolated static let room = try! RoomId("!repliers:example.org")
    /// A fourth member.
    nonisolated static let carol = try! UserId("@carol:example.org")
    /// Another room, where a stale relation row names the root.
    nonisolated static let elsewhere = try! RoomId("!elsewhere:example.org")

    /// Four people reply, alice twice (first and last): the root's row names alice, the account and carol, latest first,
    /// bob (the earliest) dropped by the limit, and alice's last reply's day and time (UTC) as the latest reply, with its
    /// calendar day, from which the bar says "today" or the reply's age as Slack does.
    @Test func repliersBarShowsTheLatestThreeRepliersLatestFirst() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Repliers", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.bob, body: "root", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
            Self.reply("$r2", from: PresentationStore.alice, at: 1_700_000_120_000),
            Self.reply("$r3", from: Self.carol, at: 1_700_000_180_000),
            Self.reply("$r4", from: PresentationStore.me, at: 1_700_000_240_000),
            Self.reply("$r5", from: PresentationStore.alice, at: 1_700_000_300_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        await frames.run { model.statistics.applications == 1 }
        let replies = Self.replies(of: "$root", in: model)

        #expect(replies?.repliers.map(\.user) == [PresentationStore.alice, PresentationStore.me, Self.carol])
        #expect(replies?.day == "Nov 14")
        #expect(replies?.time == "10:18\u{202F}PM")
        #expect(replies?.stamp == (try DayStamp(year: 2023, month: 11, day: 14)))
        await store.release()
    }

    @Test func theTimeAndFirstPortraitBelongToTheSameLatestReplyEvenWithClockSkew() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Repliers", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.bob, body: "root", at: 1_700_000_000_000),
            Self.reply("$early", from: PresentationStore.alice, at: 1_700_000_300_000),
            Self.reply("$middle", from: PresentationStore.bob, at: 1_700_000_600_000),
            Self.reply("$latest", from: PresentationStore.alice, at: 1_700_000_060_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        let summary = Self.replies(of: "$root", in: model)
        #expect(summary?.repliers.map(\.user) == [PresentationStore.alice, PresentationStore.bob])
        #expect(summary?.time == "10:14\u{202F}PM")
        await store.release()
    }

    /// Bob and carol reply, carol last; the account blocked carol: the bar names bob alone and bob's reply's time, as the
    /// count leaves carol's reply out.
    @Test func blockedRepliersAreLeftOut() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Repliers", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "root", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
            Self.reply("$r2", from: Self.carol, at: 1_700_000_120_000),
        ])
        try await store.ignore([Self.carol])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        await frames.run { model.statistics.applications == 1 }
        let replies = Self.replies(of: "$root", in: model)

        #expect(replies?.repliers.map(\.user) == [PresentationStore.bob])
        #expect(replies?.time == "10:14\u{202F}PM")
        await store.release()
    }

    /// A relation row of another room that names the root and still says valid (that room is not recomputed yet) is no
    /// reply of the root's thread: the bar names bob alone and bob's reply's time, not carol's later stale one.
    @Test func staleReplyRowOfAnotherRoomIsLeftOut() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Repliers", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.join(Self.elsewhere, name: "Elsewhere", members: [Self.carol])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "root", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
        ])
        try await store.sync([Self.reply("$stale", from: Self.carol, at: 1_700_000_120_000, in: Self.elsewhere)])
        let stale = try EventId("$stale")
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(stale) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the stale reply is not interned"))
            }
            try txn.execute(staleRelationWrite, reference.nid, effect: .bookkeeping)
        }
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        await frames.run { model.statistics.applications == 1 }
        let replies = Self.replies(of: "$root", in: model)

        #expect(replies?.repliers.map(\.user) == [PresentationStore.bob])
        #expect(replies?.time == "10:14\u{202F}PM")
        await store.release()
    }

    /// A reply of `sender` in the root's thread, stored in `room`.
    nonisolated static func reply(_ id: String, from sender: UserId, at timestamp: Int64, in room: RoomId = room) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#,
            at: timestamp)
    }

    /// The replies summary of the row of `event` in `model`.
    static func replies(of event: String, in model: TimelineModel) -> RepliesSummary? {
        model.rows.compactMap { row -> RepliesSummary? in
            guard case .message(let message) = row.content, message.header.event.rawValue == event else {
                return nil
            }
            return message.header.replies
        }.first
    }
}

/// Marks a relation row valid, as a room whose recomputation has not run yet still holds it.
/// Binds the relating event.
private let staleRelationWrite: some StoreStatement<EventNid> = SyncModule.statement(
    "UPDATE event_relation SET validity = 1, validity_reason = NULL WHERE relating_nid = ?"
)
