import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Server notices in the ledger (PN 3 `server_notices.md` row, DC 9.9): notices in the room tagged
/// `m.server_notice` are ordinary candidates; an `m.server_notice` message anywhere else is ignored, so it is
/// recorded `suppressed(.serverNoticeOutsideNoticeRoom)` and never presented, however it reaches a decision
/// (placed clear, decrypted after its grace began, or decrypted before its catch-up ranking), and an edit into one
/// never changes a shown notification.
@Suite(.scratchDirectory)
struct ServerNoticeLedgerTests {
    /// Another member.
    static let alice = try! UserId("@alice:example.org")
    /// A third member.
    static let bob = try! UserId("@bob:example.org")
    /// The room tagged `m.server_notice`.
    static let notices = try! RoomId("!notices:example.org")
    /// A room without the tag.
    static let group = try! RoomId("!group:example.org")
    /// Two hours in milliseconds: a server age that makes an arrival catch-up.
    static let twoHours: Int64 = 7_200_000
    /// The content of a server notice.
    static let notice: JSONValue = [
        "msgtype": "m.server_notice", "body": "Usage limit reached", "server_notice_type": "m.server_notice.usage_limit_reached",
    ]

    /// The same server notice placed live in both rooms: the untagged room's candidate is suppressed and never
    /// presented, the tagged room's is shown as its own message notification with the notice's text.
    @Test func liveServerNoticeIsPresentedOnlyInTheTaggedNoticeRoom() async throws {
        // Arrange
        let fixture = try await Self.prepared()

        // Act
        try await fixture.sync(Self.group, [.event("$spoof", from: Self.alice, type: "m.room.message", content: Self.notice)], origin: LedgerOrigins.live())
        try await fixture.sync(
            Self.notices, [.event("$real", from: Self.alice, type: "m.room.message", content: Self.notice)], origin: LedgerOrigins.live(since: "s2"))
        let spoofed = try await fixture.candidate(Self.group, try EventId("$spoof"))
        let real = try await fixture.candidate(Self.notices, try EventId("$real"))
        let presented = try await fixture.presented()

        // Assert
        #expect(spoofed?.state == .suppressed(.serverNoticeOutsideNoticeRoom))
        #expect(real?.state == .shown(.individual))
        #expect(presented.count == 1)
        guard case .message(_, _, .text(let preview))? = presented.first?.request?.text else {
            Issue.record("expected a message text, got \(String(describing: presented.first?.request?.text))")
            return
        }
        #expect(preview == UserText("Usage limit reached"))
        await fixture.release()
    }

    /// A live encrypted event in the untagged room waits for its key; when it decrypts to a server notice it is
    /// suppressed, not presented.
    @Test func encryptedServerNoticeOutsideTheNoticeRoomIsSuppressedWhenItDecrypts() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.group, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let waiting = try await fixture.candidate(Self.group, try EventId("$held"))

        // Act
        try await fixture.decrypt(Self.group, try EventId("$held"), type: "m.room.message", content: Self.notice)
        let decided = try await fixture.candidate(Self.group, try EventId("$held"))
        let presented = try await fixture.presented()

        // Assert
        #expect(waiting?.state == .awaitingDecryption)
        #expect(decided?.state == .suppressed(.serverNoticeOutsideNoticeRoom))
        #expect(presented.isEmpty)
        await fixture.release()
    }

    /// PN-T4 for the same decrypted notice: the counts leave it uncounted, as the ledger suppresses it, so the room
    /// whose only new event it is shows nothing to notify and nothing unread.
    @Test func decryptedServerNoticeOutsideTheNoticeRoomIsNeitherCountedNorPresented() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.group, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())

        // Act
        try await fixture.decrypt(Self.group, try EventId("$held"), type: "m.room.message", content: Self.notice)
        let decided = try await fixture.candidate(Self.group, try EventId("$held"))
        let counts = try await fixture.read { snapshot throws(StoreFailure) in try UnreadRead.counts(of: Self.group, account: LedgerFixture.me, in: snapshot) }

        // Assert
        #expect(decided?.state == .suppressed(.serverNoticeOutsideNoticeRoom))
        guard case .counted(let room) = counts else {
            Issue.record("expected counts for the room, got \(counts)")
            return
        }
        #expect(room.total.notify.value == 0)
        #expect(room.main.unread == .exact(0))
        await fixture.release()
    }

    /// A catch-up encrypted event placed by a partial segment decrypts to a server notice before the response's
    /// final segment: the final segment's ranking suppresses it instead of presenting it.
    @Test func catchUpServerNoticeDecryptedBeforeTheFinalSegmentIsSuppressedAtRanking() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.group, [.encrypted("$early", from: Self.alice, age: Self.twoHours)], origin: LedgerOrigins.catchUp(.partial(index: 0), since: "r1"))
        try await fixture.decrypt(Self.group, try EventId("$early"), type: "m.room.message", content: Self.notice)
        let pending = try await fixture.candidate(Self.group, try EventId("$early"))

        // Act
        try await fixture.sync(Self.group, [.text("$after", from: Self.bob, "later", age: Self.twoHours)], origin: LedgerOrigins.catchUp(.final(index: 1), since: "r1"))
        let decided = try await fixture.candidate(Self.group, try EventId("$early"))
        let other = try await fixture.candidate(Self.group, try EventId("$after"))

        // Assert
        #expect(pending?.state == .pendingCatchUp)
        #expect(decided?.state == .suppressed(.serverNoticeOutsideNoticeRoom))
        #expect(other?.state.isVisible == true)
        await fixture.release()
    }

    /// A shown text message edited into a server notice in the untagged room keeps its notification text: the edit
    /// is ignored, so the notification never shows the spoofed notice.
    @Test func editIntoServerNoticeOutsideTheNoticeRoomLeavesTheNotificationText() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await fixture.sync(Self.group, [.text("$m1", from: Self.alice, "hello")], origin: LedgerOrigins.live())
        let edit: JSONValue = [
            "msgtype": "m.text", "body": "* Usage limit reached", "m.new_content": Self.notice,
            "m.relates_to": ["rel_type": "m.replace", "event_id": "$m1"],
        ]

        // Act
        try await fixture.sync(Self.group, [.event("$edit", from: Self.alice, type: "m.room.message", content: edit)], origin: LedgerOrigins.live(since: "s2"))
        let candidate = try await fixture.candidate(Self.group, try EventId("$m1"))
        let presented = try await fixture.presented()

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(presented.count == 1)
        guard case .message(_, _, .text(let preview))? = presented.first?.request?.text else {
            Issue.record("expected a message text, got \(String(describing: presented.first?.request?.text))")
            return
        }
        #expect(preview == UserText("hello"))
        await fixture.release()
    }

    /// A fixture with both rooms (the user, Alice and Bob joined) and the notices room tagged `m.server_notice`.
    static func prepared() async throws -> LedgerFixture {
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.notices, members: [Self.alice, Self.bob])
        try await fixture.createRoom(Self.group, members: [Self.alice, Self.bob])
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(Self.notices)
            try txn.execute(
                TestTagWrite.room, Parameters(nid.value, Array(#"{"tags":{"m.server_notice":{}}}"#.utf8)),
                effect: .changes([.accountData: [.room(Self.notices)]]))
        }
        return fixture
    }
}

/// Writes a room's `m.tag` document as DC's room account-data writer does (`updated_commit` is the pending commit).
enum TestTagWrite: StoreStatement {
    /// The room's document.
    case room

    /// The room and the content bytes.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?1, 'm.tag', ?2, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
