import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A new room opens on its intro alone, as Slack's channels and DMs do: the creation shows no row, and the creator's own
/// join and the settings, name and encryption the creator sends right after `m.room.create` show nothing of their own;
/// someone else's change ends the setup, and every change after it shows as itself. A direct conversation's opening
/// memberships show nothing.
@MainActor
@Suite(.scratchDirectory)
struct CreationSetupTests {
    /// The account's opening direct invitation is visible to sync before its account data can make the round trip.
    @Test(arguments: [true, false])
    func openingDirectInviteDoesNotFlashAboveTheFirstMessage(direct: Bool) async throws {
        let store = try await PresentationStore.make()
        let me = PresentationStore.me.rawValue
        try await store.join(Self.room, name: "", creator: PresentationStore.me)
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, from: me, at: 1),
            Self.state("$joined", type: "m.room.member", key: me, content: #"{"membership":"join"}"#, from: me, at: 2),
            Self.state("$invite", type: "m.room.member", key: PresentationStore.alice.rawValue,
                       content: #"{"membership":"invite","is_direct":\#(direct)}"#, from: me, at: 3),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_004),
        ])

        let rows = await TimelineProbe.open(store, room: Self.room).rows
        await store.release()

        #expect(Self.events(of: rows) == (direct ? ["$hello"] : ["$invite", "$hello"]))
    }

    static let room = try! RoomId("!setup:example.org")

    @Test func openingAShortConversationIncludesTheSetupBehindACrowdOfInvites() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Team lunch", members: [PresentationStore.alice])
        var events = [
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$rules", type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 2),
            Self.state("$name", type: "m.room.name", content: #"{"name":"Team lunch"}"#, at: 3),
        ]
        events += (0..<26).map { index in
            Self.state("$invite\(index)", type: "m.room.member", key: "@lunch\(index):example.org",
                       content: #"{"membership":"invite"}"#, at: 4 + Int64(index))
        }
        events.append(TestMessage("$meeting", in: Self.room, body: "By the steps?", at: 1_700_000_000_030))
        try await store.sync(events)
        let context = store.timelineContext(frames: TestFrames())
        let key = TimelineKey(account: context.account, room: Self.room, thread: .main)
        let opening = try #require(await TimelineModel.prepareOpening(
            context: context, key: key, at: .liveEnd, visibility: .everything, speculative: false))
        let rows = opening.window.value.items
        await store.release()

        #expect(Self.events(of: rows) == ["$meeting"])
        #expect(rows.contains { if case .collapsedRun = $0.content { true } else { false } })
    }

    /// The creation, the creator's join, join rules, history visibility, encryption and name show no row; the invitation
    /// that follows, the first message and a later name change by the creator each show.
    @Test func creatorsSetupShowsNoRow() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Setup", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$rules", type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 3),
            Self.state("$history", type: "m.room.history_visibility", content: #"{"history_visibility":"shared"}"#, at: 4),
            Self.state("$encryption", type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: 5),
            Self.state("$name", type: "m.room.name", content: #"{"name":"Setup"}"#, at: 6),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 7),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_008),
            Self.state("$rename", type: "m.room.name", content: #"{"name":"Setup, renamed"}"#, at: 9),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.events
        await store.release()

        #expect(!shown.contains("$create"))
        for folded in ["$join", "$rules", "$history", "$encryption", "$name"] {
            #expect(!shown.contains(folded), "\(folded) shows")
        }
        #expect(shown.contains("$invite"))
        #expect(shown.contains("$hello"))
        #expect(shown.contains("$rename"))
    }

    /// A change someone else makes right after the creation is no setup: it shows, and the creator's changes after it
    /// show too.
    @Test func anotherPersonsChangeEndsTheSetup() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Setup", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$bobName", type: "m.room.name", content: #"{"name":"Bob's"}"#, from: "@bob:example.org", at: 2),
            Self.state("$rules", type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 3),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.events
        await store.release()

        #expect(!shown.contains("$create"))
        #expect(shown.contains("$bobName"))
        #expect(shown.contains("$rules"))
    }

    /// A direct conversation opens on the intro alone, as Slack's DMs do: its creation row, the creator's setup, the
    /// invitation, the other person's join and the names both take show nothing; the first message shows, and so does a
    /// membership change after it. The same rows in a room that is not direct fold the invitation and joins into one run, with no creation row.
    @Test func directConversationOpensOnTheIntroAlone() async throws {
        let opening = [
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$encryption", type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: 3),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 4),
            Self.state("$meJoin", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join"}"#, from: "@me:example.org", at: 5),
            Self.state("$meName", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join","displayname":"Me"}"#, from: "@me:example.org", at: 6),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_007),
            Self.state("$aliceName", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice C"}"#, at: 8),
        ]
        let direct = try await PresentationStore.make()
        try await direct.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await direct.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!setup:example.org"]}"#)
        try await direct.sync(opening)
        let plain = try await PresentationStore.make()
        try await plain.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await plain.sync(opening)

        let directShown = await TimelineProbe.open(direct, room: Self.room).rows
        let plainShown = await TimelineProbe.open(plain, room: Self.room).rows
        await direct.release()
        await plain.release()

        #expect(Self.events(of: directShown) == ["$hello", "$aliceName"])
        #expect(!directShown.contains { if case .collapsedRun = $0.content { true } else { false } })
        #expect(Self.events(of: plainShown) == ["$hello", "$aliceName"])
        #expect(plainShown.contains { if case .collapsedRun = $0.content { true } else { false } })
    }

    /// A direct conversation whose other person leaves before anyone writes: the opening's invitation and joins still
    /// show nothing, but the departure ends the opening and shows, so the conversation says why nobody else is in it.
    /// Declined and withdrawn invitations show the same way.
    @Test func departureInADirectOpeningShows() async throws {
        let opening = [
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 3),
            Self.state("$meJoin", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join"}"#, from: "@me:example.org", at: 4),
            Self.state("$leave", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"leave"}"#, previous: #"{"membership":"join"}"#, at: 5),
        ]
        let declining = [
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$inviteBob", type: "m.room.member", key: "@bob:example.org", content: #"{"membership":"invite"}"#, at: 3),
            Self.state(
                "$decline", type: "m.room.member", key: "@bob:example.org", content: #"{"membership":"leave"}"#, from: "@bob:example.org",
                previous: #"{"membership":"invite"}"#, at: 4),
        ]
        let left = try await Self.direct(opening)
        let declined = try await Self.direct(declining)

        let leftShown = await TimelineProbe.open(left, room: Self.room).rows
        let declinedShown = await TimelineProbe.open(declined, room: Self.room).rows
        await left.release()
        await declined.release()

        #expect(Self.events(of: leftShown) == ["$leave"])
        #expect(Self.events(of: declinedShown) == ["$decline"])
    }

    /// A room set up as `createRoom` with invitations does it (the 2026 gallery's new channel, the design corpus's Design
    /// Review): the creator's invitations show, but the name, topic and profile the creator sets after them still fold
    /// into the opening, and the joins that answer the invitations fold with them into one run that names the
    /// people who joined, never the creator.
    @Test func creatorsInvitationsKeepTheSetupGoing() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Setup", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join"}"#, at: 2),
            Self.state("$inviteBob", type: "m.room.member", key: "@bob:example.org", content: #"{"membership":"invite"}"#, at: 3),
            Self.state("$inviteMe", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 4),
            Self.state("$name", type: "m.room.name", content: #"{"name":"Design Review"}"#, at: 5),
            Self.state("$topic", type: "m.room.topic", content: #"{"topic":"Reviews"}"#, at: 6),
            Self.state("$profile", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 7),
            Self.state("$bobJoin", type: "m.room.member", key: "@bob:example.org", content: #"{"membership":"join","displayname":"Bob"}"#, from: "@bob:example.org", at: 8),
            Self.state("$meJoin", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join","displayname":"Me"}"#, from: "@me:example.org", at: 9),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_010),
        ])

        let rows = await TimelineProbe.open(store, room: Self.room).rows
        await store.release()

        let runs = rows.compactMap { row -> CollapsedRun? in if case .collapsedRun(let run) = row.content { run } else { nil } }
        #expect(Self.events(of: rows) == ["$hello"])
        #expect(runs.count == 1)
        let joined = runs.first?.changes.filter { $0.kind == .joined }.map(\.subject.rawValue) ?? []
        #expect(joined == ["@bob:example.org", "@me:example.org"])
        #expect(runs.first?.changes.contains { $0.subject.rawValue == "@alice:example.org" } == false)
    }

    /// Whether a room is direct is read with every page and the timeline reads again when it changes, so `m.direct`
    /// listing the room after its window showed hides its opening memberships, with no new row in the room.
    @Test func directnessArrivingLaterHidesTheOpening() async throws {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 3),
            Self.state("$meJoin", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join"}"#, from: "@me:example.org", at: 4),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_005),
        ])
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.events

        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!setup:example.org"]}"#)
        await timeline.nextWindow()
        let after = timeline.events
        await store.release()

        #expect(!before.contains("$create"), "\(before)")
        #expect(after == ["$hello"])
    }

    /// A store whose room `!setup` is direct with Alice, holding `opening`.
    static func direct(_ opening: [TestMessage]) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!setup:example.org"]}"#)
        try await store.sync(opening)
        return store
    }

    /// The event IDs of `rows`' event rows, in order.
    static func events(of rows: [TimelineItem]) -> [String] {
        rows.compactMap { row -> String? in
            if case .item(.event(let event)) = row.id { event.rawValue } else { nil }
        }
    }

    /// A state event of `type` with `content` sent by `sender` (Alice by default), `offset` milliseconds after a fixed
    /// instant.
    static func state(
        _ id: String, type: String, key: String = "", content: String, from sender: String = "@alice:example.org", previous: String? = nil, at offset: Int64
    ) -> TestMessage {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return TestMessage(
            id, in: room, from: try! UserId(sender), type: type, extra: #","state_key":"\#(key)""# + unsigned, content: content, at: 1_700_000_000_000 + offset)
    }
}
