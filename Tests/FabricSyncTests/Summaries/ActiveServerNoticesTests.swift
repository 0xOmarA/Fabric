import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The account's active server notices (DC 9.9, 9.11; `server_notices.md`): the pinned `m.server_notice` messages of the
/// joined room tagged `m.server_notice`, with the members the special UI shows, and the commits that can change them.
@Suite(.scratchDirectory)
struct ActiveServerNoticesTests {
    /// The notices room.
    static let room = try! RoomId("!notices:example.org")

    /// A usage-limit notice pinned in the tagged room is one active notice with its body, type, admin contact and limit
    /// type.
    @Test func pinnedUsageLimitNoticeInTheTaggedRoomIsActiveWithAllItsFields() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: "[]")
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        try await fixture.tag(Self.room, ["m.server_notice"])

        // Act
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        let notices = try await fixture.notices()

        // Assert
        #expect(notices.notices == [
            ActiveServerNotice(
                room: Self.room, event: try EventId("$limit"), body: UserText("Monthly active user limit reached"), noticeType: .usageLimitReached,
                adminContact: "mailto:admin@example.org", limitType: .monthlyActiveUser, originServerTimestamp: 1_700_000_000_000)
        ])
        #expect(notices.missing.isEmpty)
    }

    /// Unpinning the notice ends it with the commit that writes the new pinned list.
    @Test func unpinningClearsTheNoticeInTheSameCommit() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        try await fixture.tag(Self.room, ["m.server_notice"])
        let pinned = try await fixture.notices()

        // Act
        let unpin = try await fixture.setState(of: Self.room, pinned: "[]")
        let unpinned = try await fixture.notices()

        // Assert
        #expect(pinned.notices.map(\.event) == [try EventId("$limit")])
        #expect(unpinned.notices.isEmpty)
        #expect(ActiveServerNoticesReading.touches(unpin.changes))
    }

    /// An ordinary message pinned in the notices room is shown as an ordinary pin, never as a notice.
    @Test func pinnedOrdinaryMessageIsNotANotice() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$text"]"#)
        try await fixture.sync(Self.room, [PinsFixture.text("$text")])

        // Act
        try await fixture.tag(Self.room, ["m.server_notice"])
        let notices = try await fixture.notices()

        // Assert
        #expect(notices == .none)
    }

    /// A pinned `m.server_notice` in a room whose tags do not include `m.server_notice` is no notice.
    @Test func pinnedNoticeInAnUntaggedRoomIsNotANotice() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.tag(Self.room, ["m.favourite"])

        // Act
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        let notices = try await fixture.notices()

        // Assert
        #expect(notices == .none)
    }

    /// Leaving the tagged notices room ends its notice: the room keeps its tag, its pinned list and the stored notice,
    /// but only a joined room is the notices room, and the leave's commit concerns the read.
    @Test func leavingTheTaggedRoomEndsItsNotice() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        try await fixture.tag(Self.room, ["m.server_notice"])
        let joined = try await fixture.notices()

        // Act
        let leave = try await fixture.leave(Self.room)
        let left = try await fixture.notices()
        let pins = try await fixture.pins(of: Self.room)

        // Assert
        #expect(joined.notices.map(\.event) == [try EventId("$limit")])
        #expect(left == .none)
        #expect(pins.activeNotices.map(\.event) == [try EventId("$limit")])
        #expect(ActiveServerNoticesReading.touches(leave.changes))
    }

    /// Tagging the room later makes its pinned notice active, and that tag write concerns the read.
    @Test func taggingTheRoomLaterMakesItsPinnedNoticeActive() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        let untagged = try await fixture.notices()

        // Act
        let tagging = try await fixture.tag(Self.room, ["m.server_notice"])
        let tagged = try await fixture.notices()

        // Assert
        #expect(untagged == .none)
        #expect(tagged.notices.map(\.event) == [try EventId("$limit")])
        #expect(ActiveServerNoticesReading.touches(tagging.changes))
    }

    /// A pinned event the store lacks is listed as missing; fetched through the event loader it is stored and then
    /// appears as a notice, and the fetch's commit concerns the read.
    @Test func pinnedEventAbsentFromTheStoreIsFetchedThroughTheLoaderAndThenAppears() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.tag(Self.room, ["m.server_notice"])
        fixture.server.script(try EventId("$limit"), .event(PinsFixture.eventJSON(PinsFixture.notice("$limit"), in: Self.room)))
        let before = try await fixture.notices()

        // Act
        let load = await fixture.fetch(try EventId("$limit"), in: Self.room)
        let after = try await fixture.notices()

        // Assert
        #expect(before.notices.isEmpty)
        #expect(before.missing == [PinnedEventReference(room: Self.room, event: try EventId("$limit"))])
        guard case .stored = load else {
            Issue.record("not stored: \(load)")
            return
        }
        #expect(after.notices.map(\.event) == [try EventId("$limit")])
        #expect(after.missing.isEmpty)
        #expect(fixture.server.targets.count == 1)
    }

    /// Redacting the pinned notice removes it, and the redaction's commit concerns the read.
    @Test func redactionRemovesTheNotice() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$limit"]"#)
        try await fixture.sync(Self.room, [PinsFixture.notice("$limit")])
        try await fixture.tag(Self.room, ["m.server_notice"])

        // Act
        let redaction = try await fixture.sync(Self.room, [PinsFixture.redaction("$redaction", of: "$limit")])
        let notices = try await fixture.notices()

        // Assert
        #expect(notices == .none)
        #expect(ActiveServerNoticesReading.touches(redaction.changes))
    }

    /// An encrypted pin that decrypts to a notice becomes active, and the decryption's commit concerns the read.
    @Test func decryptedNoticeBecomesActive() async throws {
        // Arrange
        let fixture = try await PinsFixture.make()
        try await fixture.setState(of: Self.room, pinned: #"["$sealed"]"#)
        try await fixture.sync(Self.room, [UnreadEvent.encrypted("$sealed")])
        try await fixture.tag(Self.room, ["m.server_notice"])
        let undecrypted = try await fixture.notices()

        // Act
        let decryption = try await fixture.decrypt(try EventId("$sealed"), in: Self.room, type: "m.room.message", content: PinsFixture.noticeContent)
        let decrypted = try await fixture.notices()

        // Assert
        #expect(undecrypted == .none)
        #expect(decrypted.notices.map(\.event) == [try EventId("$sealed")])
        #expect(ActiveServerNoticesReading.touches(decryption.changes))
    }

    /// A commit that only moves another user's receipt does not concern the read.
    @Test func receiptOnlyCommitDoesNotConcernTheNotices() async throws {
        // Arrange
        let changes = DirtySet([.othersReceipts: [.room(Self.room)], .receipts: [.room(Self.room)], .unreadCounts: [.room(Self.room)]])

        // Act
        let touched = ActiveServerNoticesReading.touches(changes)

        // Assert
        #expect(!touched)
    }
}
