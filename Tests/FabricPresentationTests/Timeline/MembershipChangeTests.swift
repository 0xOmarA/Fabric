import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The `m.room.member` transition table (`m.room.member.yaml`; DESIGN C11): every (previous, new) cell, sent by the
/// member and by someone else, with `unsigned.prev_content` present and absent (absent means `leave`). Each event sits
/// between two messages, so it is a row of its own or no row at all; the cells are split over two rooms, so each room's
/// first window holds all of its cells.
@MainActor
@Suite(.scratchDirectory)
struct MembershipChangeTests {
    /// The room.
    nonisolated static let room = try! RoomId("!members:example.org")
    /// The room holding the second half of the table's cells, so each room's window holds all of its cells.
    nonisolated static let secondRoom = try! RoomId("!members2:example.org")
    /// The memberships of the table.
    static let states = ["invite", "join", "leave", "ban", "knock"]

    /// Every cell of the table shows the line DESIGN C11 gives it, or none for the no-change and must-never-happen cells
    /// and for a leave whose previous membership is unknown.
    @Test func membershipTransitionsFollowTheSpecTable() async throws {
        // Arrange
        let cases = try Self.cases()
        let halves = [Array(cases.prefix(cases.count / 2)), Array(cases.dropFirst(cases.count / 2))]
        let rooms = [Self.room, Self.secondRoom]
        let store = try await PresentationStore.make()
        for (room, half) in zip(rooms, halves) {
            try await store.join(room, name: "Members", members: [PresentationStore.alice])
            var messages: [TestMessage] = []
            for cell in half {
                let base = 1_700_000_000_000 + Int64(cell.index) * 10
                messages.append(TestMessage("$spacer\(cell.index)", in: room, body: "spacer \(cell.index)", at: base))
                messages.append(cell.event(in: room, at: base + 1))
            }
            try await store.sync(messages)
        }

        // Act
        var shown: [MembershipChangeKind?] = []
        var spacers = 0
        for (room, half) in zip(rooms, halves) {
            let timeline = await TimelineProbe.open(store, room: room)
            spacers += timeline.events.filter { $0.hasPrefix("$spacer") }.count
            shown += half.map { cell -> MembershipChangeKind? in
                guard case .membership(let change)? = timeline.content(of: cell.id)?.stateChange else {
                    return nil
                }
                return change.kind
            }
        }
        await store.release()

        // Assert
        #expect(spacers == cases.count)
        for (cell, kind) in zip(cases, shown) {
            #expect(kind == cell.expected, "\(cell.from ?? "absent") → \(cell.to), by \(cell.bySubject ? "the member" : "another member")")
        }
    }

    /// A leave by someone else with no `prev_content` is leave → leave, no change: no line, also when the store holds the
    /// join event `replaces_state` names (Fabric never substitutes it).
    @Test func leaveWithoutPrevContentBySomeoneElseIsNoChange() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Members", members: [PresentationStore.alice])
        try await store.sync([
            Self.member("$join", subject: "@sam:example.org", sender: "@sam:example.org", content: #"{"membership":"join"}"#, unsigned: "", at: 1_700_000_100_000),
            TestMessage("$spacer", in: Self.room, body: "between", at: 1_700_000_150_000),
            Self.member(
                "$leave", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"leave"}"#,
                unsigned: #","unsigned":{"replaces_state":"$join"}"#, at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        await store.release()

        // Assert
        #expect(!timeline.events.contains("$leave"))
        #expect(timeline.events.contains("$join"))
    }

    /// knock → leave sent by the member is a withdrawn request, not "left".
    @Test func knockRetractedBySelf() async throws {
        // Arrange
        let event = Self.member(
            "$cell", subject: "@sam:example.org", sender: "@sam:example.org", content: #"{"membership":"leave"}"#,
            unsigned: #","unsigned":{"prev_content":{"membership":"knock"}}"#, at: 1_700_000_200_000)

        // Act
        let kind = try await Self.kind(of: event)

        // Assert
        #expect(kind == .knockWithdrawn)
    }

    /// knock → leave sent by a moderator is a declined request, not a removal.
    @Test func knockDeniedByModerator() async throws {
        // Arrange
        let event = Self.member(
            "$cell", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"leave"}"#,
            unsigned: #","unsigned":{"prev_content":{"membership":"knock"}}"#, at: 1_700_000_200_000)

        // Act
        let kind = try await Self.kind(of: event)

        // Assert
        #expect(kind == .knockDeclined)
    }

    /// knock → invite is an accepted request, not a plain invitation.
    @Test func knockAcceptedIsNotAPlainInvite() async throws {
        // Arrange
        let event = Self.member(
            "$cell", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"invite"}"#,
            unsigned: #","unsigned":{"prev_content":{"membership":"knock"}}"#, at: 1_700_000_200_000)

        // Act
        let kind = try await Self.kind(of: event)

        // Assert
        #expect(kind == .knockAccepted)
    }

    /// invite → invite changes nothing and shows no line.
    @Test func inviteToInviteShowsNoLine() async throws {
        // Arrange
        let event = Self.member(
            "$cell", subject: "@sam:example.org", sender: "@alice:example.org", content: #"{"membership":"invite"}"#,
            unsigned: #","unsigned":{"prev_content":{"membership":"invite"}}"#, at: 1_700_000_200_000)

        // Act
        let kind = try await Self.kind(of: event)

        // Assert
        #expect(kind == nil)
    }

    /// The kind of the line `event` shows alone in a room, `nil` for no line.
    static func kind(of event: TestMessage) async throws -> MembershipChangeKind? {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Members", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$before", in: room, body: "before", at: 1_700_000_100_000), event])
        let timeline = await TimelineProbe.open(store, room: room)
        let change = timeline.content(of: event.id)?.stateChange
        await store.release()
        guard case .membership(let membership)? = change else {
            return nil
        }
        return membership.kind
    }

    /// An `m.room.member` event about `subject` sent by `sender`, with `unsigned` (JSON text starting with a comma, or
    /// empty) after the common members.
    nonisolated static func member(
        _ id: String, subject: String, sender: String, content: String, unsigned: String, in room: RoomId = room, at timestamp: Int64
    ) -> TestMessage {
        TestMessage(id, in: room, from: try! UserId(sender), type: "m.room.member", extra: #","state_key":"\#(subject)""# + unsigned, content: content, at: timestamp)
    }

    /// Every cell, twice (by the member and by Alice), with `prev_content` and without it.
    static func cases() throws -> [MembershipCell] {
        var cells: [MembershipCell] = []
        var index = 0
        for from in states.map(Optional.some) + [nil] {
            for to in states {
                for bySubject in [true, false] {
                    cells.append(MembershipCell(index: index, from: from, to: to, bySubject: bySubject))
                    index += 1
                }
            }
        }
        return cells
    }
}

/// One cell of the table under test.
struct MembershipCell: Sendable {
    /// Its number, which names its member and event.
    let index: Int
    /// The previous membership, `nil` when `prev_content` is absent.
    let from: String?
    /// The new membership.
    let to: String
    /// Whether the member sent the event.
    let bySubject: Bool

    /// The event's ID.
    var id: String {
        "$cell\(index)"
    }

    /// The member.
    var subject: String {
        "@m\(index):example.org"
    }

    /// The event in `room`: a join over a join renames the member from "Old" to "New".
    func event(in room: RoomId, at timestamp: Int64) -> TestMessage {
        let unsigned = from.map { #","unsigned":{"prev_content":{"membership":"\#($0)","displayname":"Old"}}"# } ?? ""
        return MembershipChangeTests.member(
            id, subject: subject, sender: bySubject ? subject : "@alice:example.org", content: #"{"membership":"\#(to)","displayname":"New"}"#,
            unsigned: unsigned, in: room, at: timestamp)
    }

    /// The line DESIGN C11's table gives the cell, `nil` for none.
    var expected: MembershipChangeKind? {
        switch (from ?? "leave", to) {
        case ("leave", "invite"): .invited
        case ("leave", "join"), ("invite", "join"): .joined
        case ("invite", "leave"): bySubject ? .declinedInvite : .inviteWithdrawn
        case ("join", "leave"): bySubject ? .left : .kicked
        case ("join", "ban"): .kickedAndBanned
        case ("leave", "ban"), ("invite", "ban"), ("knock", "ban"): .banned
        case ("ban", "leave"): .unbanned
        case ("leave", "knock"): .knocked
        case ("invite", "knock"): .knockedAgain
        case ("knock", "invite"): .knockAccepted
        case ("knock", "leave"): bySubject ? .knockWithdrawn : .knockDeclined
        case ("join", "join"): .profileChanged(ProfileChange(name: .set(UserText("New"), previous: UserText("Old")), avatar: .unchanged))
        default: nil
        }
    }
}
