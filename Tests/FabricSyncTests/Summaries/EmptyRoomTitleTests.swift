import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The title of a conversation everyone else left names the people who were in it by the display name each had in their
/// last membership event that carried one, never by a Matrix ID (lead, 2026-11-24; the owner's sidebar read "Empty room
/// (was @person:server)" while the messages inside named that person): the same value for the sidebar row, the header,
/// the switcher, search, notifications and the window title, which all read the summary's title.
@Suite(.scratchDirectory)
struct EmptyRoomTitleTests {
    /// Each case's room gets exactly its expected title, and the stored row equals a rebuild's (the audit is empty).
    @Test(arguments: EmptyTitleCase.allCases)
    func theTitleNamesWhoWasThereByName(_ row: EmptyTitleCase) async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make(row.rawValue)

        // Act
        try await row.drive(fixture, room: room)
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(summary?.displayName == row.expected, "\(row)")
        #expect(audit.isEmpty, "\(row): \(audit)")
    }

    /// The only member event of Bob the store holds is his leave, which names nobody: the title reads his local part.
    /// A history page then brings his join, which carries his name: the room is titled by it in that commit, without
    /// anything else happening in the room.
    @Test func aNameAHistoryPageBringsRetitlesTheRoom() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("history")
        try await fixture.join(room, state: try SummaryState.room(room) + [try LeftPeople.member("$bobLeft", "@bob:example.org", #"{"membership":"leave"}"#, at: 5, in: room)])
        let gap = try await fixture.syncLimited([try LeftPeople.message("$late", at: 6, in: room)], in: room, prevBatch: "before-late")
        let before = try await fixture.summary(room)?.displayName

        // Act
        try await fixture.paginate(
            [
                try LeftPeople.member("$bobJoined", "@bob:example.org", #"{"membership":"join","displayname":"Bob"}"#, at: 1, in: room),
                try LeftPeople.message("$hello", at: 2, in: room),
            ], into: gap, in: room)
        let after = try await fixture.summary(room)?.displayName
        let audit = try await fixture.audit([room])

        // Assert
        #expect(before == .empty(formerMembers: [UserText("bob")]))
        #expect(after == .empty(formerMembers: [UserText("Bob")]))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// A title an older build stored with the person's ID is written again by today's rule at the first drain after an
    /// update, though nothing happens in the room: the first drain names the room (one chunk) and titles it again (one
    /// chunk); a second drain does nothing.
    @Test func aTitleStoredWithAnIdIsWrittenAgainOnceAfterAnUpdate() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("stored")
        let other = RoomID.make("other")
        try await fixture.join(room, state: try SummaryState.room(room) + [try LeftPeople.bobJoined(in: room)])
        try await fixture.state(room, [try LeftPeople.member("$bobLeft", "@bob:example.org", #"{"membership":"leave"}"#, at: 5, in: room)])
        try await fixture.join(other, state: try SummaryState.room(other, members: [TestMember("@carol:example.org", "join", name: "Carol")]))
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(OlderBuildTitle.withTheId, NoBindings(), effect: .bookkeeping)
        }
        let stored = try await fixture.summary(room)?.displayName

        // Act
        let first = try await fixture.drainNameRule()
        let after = try await fixture.summary(room)?.displayName
        let second = try await fixture.drainNameRule()
        let audit = try await fixture.audit([room, other])

        // Assert
        #expect(stored == .empty(formerMembers: [UserText("@bob:example.org")]))
        #expect(first == 2, "one chunk names the room, one titles it again")
        #expect(after == .empty(formerMembers: [UserText("Bob")]))
        #expect(second == 0)
        #expect(audit.isEmpty, "\(audit)")
    }
}

/// One room of the title table.
enum EmptyTitleCase: String, CaseIterable, Sendable, CustomStringConvertible {
    /// Bob joined with his name and left with a leave that names nobody.
    case leftWithAStoredName
    /// Bob never had a display name in the room.
    case leftWithNoNameAnywhere
    /// Bob and Carol both left.
    case twoLeft
    /// Bob renamed himself and left while the app was closed: the next sync brings only his leave, whose previous
    /// content (his last membership) carries the new name.
    case lastLeftWhileTheAppWasClosed
    /// A room with a name of its own keeps it when everyone else left.
    case aNameOfItsOwnIsKept

    /// The case's name.
    var description: String { rawValue }

    /// Writes the case's room.
    func drive(_ fixture: SummaryFixture, room: RoomId) async throws {
        let leave = #"{"membership":"leave"}"#
        switch self {
        case .leftWithAStoredName:
            try await fixture.join(room, state: try SummaryState.room(room) + [try LeftPeople.bobJoined(in: room)])
            try await fixture.state(room, [try LeftPeople.member("$bobLeft", "@bob:example.org", leave, at: 5, in: room)])
        case .leftWithNoNameAnywhere:
            try await fixture.join(
                room, state: try SummaryState.room(room) + [try LeftPeople.member("$bobJoined", "@bob:example.org", #"{"membership":"join"}"#, at: 1, in: room)])
            try await fixture.state(room, [try LeftPeople.member("$bobLeft", "@bob:example.org", leave, at: 5, in: room)])
        case .twoLeft:
            try await fixture.join(
                room,
                state: try SummaryState.room(room) + [
                    try LeftPeople.bobJoined(in: room),
                    try LeftPeople.member("$carolJoined", "@carol:example.org", #"{"membership":"join","displayname":"Carol"}"#, at: 2, in: room),
                ])
            try await fixture.state(
                room,
                [
                    try LeftPeople.member("$bobLeft", "@bob:example.org", leave, at: 5, in: room),
                    try LeftPeople.member("$carolLeft", "@carol:example.org", leave, at: 6, in: room),
                ])
        case .lastLeftWhileTheAppWasClosed:
            try await fixture.join(room, state: try SummaryState.room(room) + [try LeftPeople.bobJoined(in: room)])
            try await fixture.state(
                room,
                [
                    try LeftPeople.member(
                        "$bobLeft", "@bob:example.org", leave, unsigned: #"{"prev_content":{"membership":"join","displayname":"Robert"}}"#, at: 9,
                        in: room)
                ])
        case .aNameOfItsOwnIsKept:
            try await fixture.join(
                room,
                state: try SummaryState.room(room, extra: [try SummaryState.event("m.room.name", "", #"{"name":"Plans"}"#, in: room)]) + [
                    try LeftPeople.bobJoined(in: room)
                ])
            try await fixture.state(room, [try LeftPeople.member("$bobLeft", "@bob:example.org", leave, at: 5, in: room)])
        }
    }

    /// The title the case's room must get.
    var expected: RoomDisplayName {
        switch self {
        case .leftWithAStoredName: .empty(formerMembers: [UserText("Bob")])
        case .leftWithNoNameAnywhere: .empty(formerMembers: [UserText("bob")])
        case .twoLeft: .empty(formerMembers: [UserText("Bob"), UserText("Carol")])
        case .lastLeftWhileTheAppWasClosed: .empty(formerMembers: [UserText("Robert")])
        case .aNameOfItsOwnIsKept: .named(UserText("Plans"))
        }
    }
}

/// Member events and messages with IDs of the test's choosing (a person's join and leave in one room need two IDs).
enum LeftPeople {
    /// Bob's join, named Bob.
    static func bobJoined(in room: RoomId) throws -> Decoded<TimelineEvent> {
        try member("$bobJoined", "@bob:example.org", #"{"membership":"join","displayname":"Bob"}"#, at: 1, in: room)
    }

    /// A member event of `user` with `content` and, when given, `unsigned`.
    static func member(
        _ id: String, _ user: String, _ content: String, unsigned: String? = nil, at timestamp: Int64, in room: RoomId
    ) throws -> Decoded<TimelineEvent> {
        let extra = unsigned.map { #","unsigned":\#($0)"# } ?? ""
        return try RoomEvents.decode(
            #"{"event_id":"\#(id)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":\#(timestamp),"content":\#(content)\#(extra)}"#,
            in: room)
    }

    /// A message from Bob.
    static func message(_ id: String, at timestamp: Int64, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.decode(
            #"{"event_id":"\#(id)","type":"m.room.message","sender":"@bob:example.org","origin_server_ts":\#(timestamp),"content":{"msgtype":"m.text","body":"hello"}}"#,
            in: room)
    }
}

/// A title an older build stored: Bob by his ID, in the one room titled as an empty room.
enum OlderBuildTitle: StoreStatement {
    /// The stored room's title.
    case withTheId

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE room_summary SET display_name = CAST('{"empty":["@bob:example.org"]}' AS BLOB) WHERE name_source = 4
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension SummaryFixture {
    /// Drains the naming rule's revision job as the first drain after a launch does; returns the chunks committed.
    func drainNameRule() async throws -> Int {
        var jobs = DeferredJobRegistry()
        try jobs.register(RoomNameRuleRevisionJob())
        let drain = JobDrain(writer: writer, readers: readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource)
        return try await drain.drainAvailable().chunks.count
    }
}
