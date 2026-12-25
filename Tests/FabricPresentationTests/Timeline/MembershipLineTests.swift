import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// What a membership line carries besides its kind (DESIGN C11): the `reason`, the member's name when the event itself
/// has none, the profile change, the third-party invitation a bound invite names, and whether the line may fold into a
/// collapsed run.
@MainActor
@Suite(.scratchDirectory)
struct MembershipLineTests {
    static let room = try! RoomId("!lines:example.org")

    @Test(arguments: [Int64(1_200_000), 86_400_000])
    func invitationAndJoinKeepTheirOwnTimes(_ delay: Int64) async throws {
        let store = try await Self.store()
        let user = "@sam:example.org"
        let start: Int64 = 1_700_000_100_000
        try await store.sync([
            Self.member("$invite", subject: user, sender: "@alice:example.org", content: #"{"membership":"invite"}"#, previous: nil, at: start),
            Self.member("$join", subject: user, sender: user, content: #"{"membership":"join"}"#, previous: #"{"membership":"invite"}"#, at: start + delay),
        ])
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let rows = timeline.rows
        await store.release()
        if delay == 86_400_000 {
            #expect(rows.compactMap { Self.change($0.content)?.kind } == [.invited, .joined])
            #expect(rows.filter { if case .daySeparator = $0.content { true } else { false } }.count == 2)
        } else {
            let summary = try #require(ActivityLineFilterTests.run(in: rows))
            let times = summary.rows.compactMap { row -> String? in
                guard case .stateChange(let state) = row.content else { return nil }
                return state.header.time
            }
            #expect(summary.changes.map(\.kind) == [.joined])
            #expect(times.count == 2 && times.first != times.last)
            #expect(summary.time == times.last)
        }
    }

    /// A removal and a ban carry the reasons their content gives.
    @Test func kickAndBanCarryTheirReason() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member(
                "$kick", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"leave","reason":"Posting spam links"}"#,
                previous: #"{"membership":"join","displayname":"Sam"}"#, at: 1_700_000_100_000),
            TestMessage("$spacer", in: Self.room, body: "between", at: 1_700_000_150_000),
            Self.member(
                "$ban", subject: "@kim:example.org", sender: "@alice:example.org", content: #"{"membership":"ban","reason":"Repeated abuse"}"#,
                previous: #"{"membership":"leave"}"#, at: 1_700_000_200_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let kick = Self.change(timeline.content(of: "$kick"))
        let ban = Self.change(timeline.content(of: "$ban"))
        await store.release()

        #expect(kick?.kind == .kicked)
        #expect(kick?.reason == UserText("Posting spam links"))
        #expect(ban?.kind == .banned)
        #expect(ban?.reason == UserText("Repeated abuse"))
    }

    /// A leave carries no `displayname`: the line names the member from the previous content.
    @Test func leaveEventNamesTheSubjectFromPreviousContent() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member(
                "$leave", subject: "@sam:example.org", sender: "@sam:example.org", content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"join","displayname":"Samantha"}"#, at: 1_700_000_100_000)
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let leave = Self.change(timeline.content(of: "$leave"))
        await store.release()

        #expect(leave?.kind == .left)
        #expect(leave?.subject == (try UserId("@sam:example.org")))
        #expect(leave?.subjectName == UserText("Samantha"))
    }

    /// A member who joined as "sam" and later set the name "Sam Taylor" is named Sam Taylor on the line of their join, as
    /// their message rows name them (Slack names a person the same way on every row), not by the name the join carried.
    @Test func joinNamesTheMemberAsTheirMessagesDo() async throws {
        let store = try await PresentationStore.make()
        let sam = try UserId("@sam:example.org")
        try await store.join(Self.room, name: "Lines", members: [PresentationStore.alice], state: [Self.samTaylor])
        try await store.sync([
            Self.member(
                "$join", subject: sam.rawValue, sender: sam.rawValue, content: #"{"membership":"join","displayname":"sam"}"#, previous: nil, at: 1_700_000_100_000),
            TestMessage("$hello", in: Self.room, from: sam, body: "hello", at: 1_700_000_110_000),
            Self.member(
                "$renamed", subject: sam.rawValue, sender: sam.rawValue, content: #"{"membership":"join","displayname":"Sam Taylor"}"#,
                previous: #"{"membership":"join","displayname":"sam"}"#, at: 1_700_000_120_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let joins = timeline.rows.flatMap { row -> [MembershipChange] in
            switch row.content {
            case .collapsedRun(let run): run.changes
            case .stateChange(let item): if case .membership(let change) = item.change { [change] } else { [] }
            default: []
            }
        }.filter { $0.subject == sam && $0.kind == .joined }
        let message = timeline.content(of: "$hello")?.messageItem?.header.senderLabel
        await store.release()

        #expect(message == .named(UserText("Sam Taylor")))
        #expect(joins.map(\.subjectName) == [UserText("Sam Taylor")])
    }

    /// A member who joined as "sam" and was then removed has no display name in the room's state now, so the room names
    /// them by their bare user ID; their join and removal lines still read "sam", the name the events carry.
    @Test func departedMemberKeepsTheNameTheirEventsCarry() async throws {
        let store = try await PresentationStore.make()
        let sam = try UserId("@sam:example.org")
        try await store.join(Self.room, name: "Lines", members: [PresentationStore.alice], state: [Self.samRemoved])
        try await store.sync([
            Self.member(
                "$join", subject: sam.rawValue, sender: sam.rawValue, content: #"{"membership":"join","displayname":"sam"}"#, previous: nil, at: 1_700_000_100_000),
            TestMessage("$hello", in: Self.room, from: sam, body: "hello", at: 1_700_000_110_000),
            Self.member(
                "$kick", subject: sam.rawValue, sender: PresentationStore.alice.rawValue, content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"join","displayname":"sam"}"#, at: 1_700_000_120_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let lines = timeline.rows.flatMap { row -> [MembershipChange] in
            switch row.content {
            case .collapsedRun(let run): run.changes
            case .stateChange(let item): if case .membership(let change) = item.change { [change] } else { [] }
            default: []
            }
        }.filter { $0.subject == sam }
        await store.release()

        #expect(lines.map(\.kind) == [.joined, .kicked])
        #expect(lines.map(\.subjectName) == [UserText("sam"), UserText("sam")])
    }

    /// Sam joined as "sam" and was removed, so the room's state names him by his bare user ID; his message rows read
    /// "sam", the name his join and removal lines read, not "@sam:example.org". Alice, still a member, keeps her name.
    @Test func departedMembersMessagesTakeTheirLastName() async throws {
        let store = try await PresentationStore.make()
        let sam = try UserId("@sam:example.org")
        try await store.join(Self.room, name: "Lines", members: [PresentationStore.alice], state: [Self.samRemoved])
        try await store.sync([
            Self.member(
                "$join", subject: sam.rawValue, sender: sam.rawValue, content: #"{"membership":"join","displayname":"sam"}"#, previous: nil, at: 1_700_000_100_000),
            TestMessage("$hello", in: Self.room, from: sam, body: "hello", at: 1_700_000_110_000),
            TestMessage("$hi", in: Self.room, from: PresentationStore.alice, body: "hi", at: 1_700_000_111_000),
            Self.member(
                "$kick", subject: sam.rawValue, sender: PresentationStore.alice.rawValue, content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"join","displayname":"sam"}"#, at: 1_700_000_120_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let labels = timeline.rows.compactMap { row -> SenderLabel? in
            if case .message(let message) = row.content { message.header.senderLabel } else { nil }
        }
        await store.release()

        #expect(labels == [.named(UserText("sam")), .named(UserText("Alice"))])
    }

    /// Sam joined with a picture and was removed, and Pat removed their picture before leaving: the room's state holds a
    /// leave for each with no picture. Sam's rows keep the picture of his last membership, as his profile card shows
    /// it (owner report 2026-11-17: the generated picture while the card showed the photo); Pat's stay without one.
    @Test func departedMembersMessagesKeepTheirLastPicture() async throws {
        let store = try await PresentationStore.make()
        let sam = try UserId("@sam:example.org")
        let pat = try UserId("@pat:example.org")
        try await store.join(Self.room, name: "Lines", members: [PresentationStore.alice], state: [Self.samRemoved, Hoisted.patGone])
        try await store.sync([
            Self.member("$join", subject: sam.rawValue, sender: sam.rawValue, content: Hoisted.samWithPhoto, previous: nil, at: 1_700_000_100_000),
            Self.member("$pat-join", subject: pat.rawValue, sender: pat.rawValue, content: Hoisted.patWithPhoto, previous: nil, at: 1_700_000_101_000),
            TestMessage("$hello", in: Self.room, from: sam, body: "hello", at: 1_700_000_110_000),
            TestMessage("$hi", in: Self.room, from: pat, body: "hi", at: 1_700_000_111_000),
            Self.member(
                "$pat-plain", subject: pat.rawValue, sender: pat.rawValue, content: #"{"membership":"join","displayname":"Pat"}"#,
                previous: Hoisted.patWithPhoto, at: 1_700_000_115_000),
            Self.member(
                "$kick", subject: sam.rawValue, sender: PresentationStore.alice.rawValue, content: #"{"membership":"leave"}"#,
                previous: Hoisted.samWithPhoto, at: 1_700_000_120_000),
            Self.member(
                "$pat-leave", subject: pat.rawValue, sender: pat.rawValue, content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"join","displayname":"Pat"}"#, at: 1_700_000_121_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let pictures = timeline.rows.compactMap { row -> String? in
            if case .message(let message) = row.content { message.header.senderAvatar?.rawValue ?? "none" } else { nil }
        }
        await store.release()

        #expect(pictures == ["mxc://example.org/sam", "none"])
    }

    /// A moderator declining a request to join (knock → leave by someone else) is a declined request, not a removal.
    @Test func rejectedKnockIsNotARemoval() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member(
                "$declined", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"knock"}"#, at: 1_700_000_100_000)
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let declined = Self.change(timeline.content(of: "$declined"))
        await store.release()

        #expect(declined?.kind == .knockDeclined)
        #expect(declined?.kind != .kicked)
    }

    /// Joins fold into one collapsed run; a removal with a reason, a ban and a declined request each stand as their own
    /// line, and the removal ends the run before it.
    @Test func removalsAndReasonsStandOutsideRuns() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member("$j1", subject: "@a1:example.org", sender: "@a1:example.org", content: #"{"membership":"join"}"#, previous: nil, at: 1_700_000_100_000),
            Self.member("$j2", subject: "@a2:example.org", sender: "@a2:example.org", content: #"{"membership":"join"}"#, previous: nil, at: 1_700_000_110_000),
            Self.member(
                "$kick", subject: "@a1:example.org", sender: "@alice:example.org", content: #"{"membership":"leave","reason":"spam"}"#,
                previous: #"{"membership":"join"}"#, at: 1_700_000_120_000),
            Self.member(
                "$ban", subject: "@a2:example.org", sender: "@alice:example.org", content: #"{"membership":"ban"}"#, previous: #"{"membership":"join"}"#,
                at: 1_700_000_130_000),
            Self.member(
                "$declined", subject: "@a3:example.org", sender: "@alice:example.org", content: #"{"membership":"leave"}"#,
                previous: #"{"membership":"knock"}"#, at: 1_700_000_140_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shapes = timeline.rows.compactMap { row -> String? in
            switch row.content {
            case .collapsedRun(let run): "run \(run.changes.map(\.kind))"
            case .stateChange(let item): if case .membership(let change) = item.change { "line \(change.kind)" } else { nil }
            default: nil
            }
        }
        await store.release()

        #expect(
            shapes == [
                "run \([MembershipChangeKind.joined, .joined])", "line \(MembershipChangeKind.kicked)", "line \(MembershipChangeKind.kickedAndBanned)",
                "line \(MembershipChangeKind.knockDeclined)",
            ])
    }

    /// An invite carrying `third_party_invite` names the invitation it binds, in place of the plain invite line.
    @Test func boundThirdPartyInviteNamesTheInvitation() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member(
                "$bound", subject: "@sam:example.org", sender: "@alice:example.org",
                content: #"{"membership":"invite","third_party_invite":{"display_name":"s...@example.com","signed":{"mxid":"@sam:example.org","token":"abc","signatures":{}}}}"#,
                previous: nil, at: 1_700_000_100_000)
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let bound = Self.change(timeline.content(of: "$bound"))
        await store.release()

        #expect(bound?.kind == .thirdPartyInviteBound(UserText("s...@example.com")))
    }

    /// A join over a join that changes only the avatar is a profile change of the avatar.
    @Test func avatarChangeIsAProfileChange() async throws {
        let store = try await Self.store()
        try await store.sync([
            Self.member(
                "$avatar", subject: "@sam:example.org", sender: "@sam:example.org",
                content: Hoisted.literal1,
                previous: Hoisted.literal2, at: 1_700_000_100_000),
            TestMessage("$spacer", in: Self.room, body: "between", at: 1_700_000_150_000),
            Self.member(
                "$same", subject: "@sam:example.org", sender: "@sam:example.org",
                content: Hoisted.literal3,
                previous: Hoisted.literal4, at: 1_700_000_200_000),
        ])

        let timeline = await TimelineProbe.open(store, room: Self.room)
        let avatar = Self.change(timeline.content(of: "$avatar"))
        await store.release()

        #expect(avatar?.kind == .profileChanged(ProfileChange(name: .unchanged, avatar: .changed)))
        #expect(!timeline.events.contains("$same"))
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Lines", members: [PresentationStore.alice])
        return store
    }

    /// Sam's member event in the room's state as it stands now, after he set the name "Sam Taylor".
    static let samTaylor =
        #"{"event_id":"$sam-now","type":"m.room.member","state_key":"@sam:example.org","sender":"@sam:example.org","origin_server_ts":1700000120000,"content":{"membership":"join","displayname":"Sam Taylor"}}"#

    /// Sam's member event in the room's state as it stands now, after Alice removed him: no display name.
    static let samRemoved =
        #"{"event_id":"$sam-gone","type":"m.room.member","state_key":"@sam:example.org","sender":"@alice:example.org","origin_server_ts":1700000120000,"content":{"membership":"leave"}}"#

    /// An `m.room.member` event with `previous` (JSON text) as its `unsigned.prev_content`.
    static func member(_ id: String, subject: String, sender: String, content: String, previous: String?, at timestamp: Int64) -> TestMessage {
        let unsigned = previous.map { #","unsigned":{"prev_content":\#($0)}"# } ?? ""
        return TestMessage(
            id, in: room, from: try! UserId(sender), type: "m.room.member", extra: #","state_key":"\#(subject)""# + unsigned, content: content, at: timestamp)
    }

    static func change(_ content: TimelineItemContent?) -> MembershipChange? {
        guard case .membership(let change)? = content?.stateChange else {
            return nil
        }
        return change
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// Sam's join, with his picture.
    static let samWithPhoto = #"{"membership":"join","displayname":"sam","avatar_url":"mxc://example.org/sam"}"#
    /// Pat's join, with a picture Pat later removed.
    static let patWithPhoto = #"{"membership":"join","displayname":"Pat","avatar_url":"mxc://example.org/pat"}"#
    /// Pat's member event in the room's state now: they left.
    static let patGone =
        #"{"event_id":"$pat-gone","type":"m.room.member","state_key":"@pat:example.org","sender":"@pat:example.org","origin_server_ts":1700000121000,"content":{"membership":"leave"}}"#
    /// A fixture text.
    static let literal1 = #"{"membership":"join","displayname":"Sam","avatar_url":"mxc://example.org/new"}"#
    /// A fixture text.
    static let literal2 = #"{"membership":"join","displayname":"Sam","avatar_url":"mxc://example.org/old"}"#
    /// A fixture text.
    static let literal3 = #"{"membership":"join","displayname":"Sam","avatar_url":"mxc://example.org/new"}"#
    /// A fixture text.
    static let literal4 = #"{"membership":"join","displayname":"Sam","avatar_url":"mxc://example.org/new"}"#
}
