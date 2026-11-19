import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The room-list preview follows the account's activity line choices (DESIGN 3.8.8.7, DC 10.3): a line the conversation
/// hides is never the preview, the newest shown line is. Of the preview's candidates two are activity lines, another
/// person's invitation (joins and leaves) and a candidate whose content does not decode (unsupported); the account's own
/// membership is never hidden. The documents are stored by the production paths, the account's through
/// `GlobalAccountData.write` and the room's through `RoomAccountDataIngest`, each read follows exactly one commit, and
/// the audit compares the incremental pointer with a rebuild from primary data.
@Suite(.scratchDirectory)
struct ActivityLinesPreviewTests {
    /// Who is invited.
    static let carol = UserID.make("@carol:example.org")

    /// Hiding joins in Settings moves a room's preview from Bob's invitation of Carol back to Bob's message, in the
    /// commit that stored the document, and showing them again brings the invitation back.
    @Test func anotherPersonsInvitationLeavesThePreviewWhileJoinsAreHidden() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("invite")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("b1", "from bob"), Self.invite("inv", of: Self.carol)], in: room)
        let before = try await fixture.summary(room)

        // Act
        try await Self.setSettings(in: fixture, #"{"joins_and_leaves":"hide"}"#)
        let hidden = try await fixture.summary(room)
        let hiddenAudit = try await fixture.audit([room])
        try await Self.setSettings(in: fixture, #"{"joins_and_leaves":"show"}"#)
        let shown = try await fixture.summary(room)
        let shownAudit = try await fixture.audit([room])

        // Assert
        #expect(before?.latest == .event(EventID.make("inv")))
        #expect(hidden?.latest == .event(EventID.make("b1")))
        #expect(hidden?.preview == .text(UserText("from bob")))
        #expect(hiddenAudit.isEmpty, "\(hiddenAudit)")
        #expect(shown?.latest == .event(EventID.make("inv")))
        #expect(shownAudit.isEmpty, "\(shownAudit)")
    }

    /// The conversation's own choice wins over Settings, both ways: Always Hide takes the invitation out while Settings
    /// show joins, and Always Show keeps it while Settings hide them.
    @Test func theConversationsChoiceWinsOverSettings() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("override")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("b1", "from bob"), Self.invite("inv", of: Self.carol)], in: room)

        // Act
        try await Self.setConversation(room, in: fixture, #"{"joins_and_leaves":"always_hide"}"#)
        let alwaysHidden = try await fixture.summary(room)
        let hiddenAudit = try await fixture.audit([room])
        try await Self.setSettings(in: fixture, #"{"joins_and_leaves":"hide"}"#)
        try await Self.setConversation(room, in: fixture, #"{"joins_and_leaves":"always_show"}"#)
        let alwaysShown = try await fixture.summary(room)
        let shownAudit = try await fixture.audit([room])

        // Assert
        #expect(alwaysHidden?.latest == .event(EventID.make("b1")))
        #expect(hiddenAudit.isEmpty, "\(hiddenAudit)")
        #expect(alwaysShown?.latest == .event(EventID.make("inv")))
        #expect(shownAudit.isEmpty, "\(shownAudit)")
    }

    /// A message whose content does not decode is an unsupported line: hiding those moves the preview back to Bob's
    /// message, and an invitation arriving while joins are hidden never becomes the preview.
    @Test func aMessageThatDoesNotDecodeLeavesThePreviewWhileUnsupportedLinesAreHidden() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("malformed")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        let malformed = TestEvent("bad", timestamp: 1_100, content: ["msgtype": "m.text"])
        try await fixture.deliver([.message("b1", "from bob"), malformed], in: room)
        let before = try await fixture.summary(room)

        // Act
        try await Self.setSettings(in: fixture, #"{"unsupported":"hide","joins_and_leaves":"hide"}"#)
        let hidden = try await fixture.summary(room)
        try await fixture.deliver([Self.invite("inv", of: Self.carol, timestamp: 1_200)], in: room)
        let afterInvite = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(Self.decodes(type: "m.room.message", ["msgtype": "m.text"]) == false)
        #expect(before?.latest == .event(EventID.make("bad")))
        #expect(hidden?.latest == .event(EventID.make("b1")))
        #expect(afterInvite?.latest == .event(EventID.make("b1")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// The account's own membership is never hidden: an invitation of the account's own user stays the preview while
    /// joins are hidden.
    @Test func theAccountsOwnInvitationIsNeverHidden() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("own")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("b1", "from bob"), Self.invite("own", of: SummaryFixture.me)], in: room)

        // Act
        try await Self.setSettings(in: fixture, #"{"joins_and_leaves":"hide","profile_changes":"hide"}"#)
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(summary?.latest == .event(EventID.make("own")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// Bob's invitation of `user`.
    static func invite(_ id: String, of user: UserId, timestamp: Int64 = 1_100) -> TestEvent {
        TestEvent(id, type: "m.room.member", sender: SummaryFixture.bob, timestamp: timestamp, stateKey: user.rawValue, content: ["membership": "invite"])
    }

    /// Whether `content` decodes as an event of `type`, as the message list decodes it.
    static func decodes(type: String, _ content: JSONValue) -> Bool {
        guard let view = try? JSONDocument.parse(content.encoded()).root, let eventType = try? EventType(type) else {
            return false
        }
        if case .valid = EventContent.decode(type: eventType, from: view) {
            return true
        }
        return false
    }

    /// Stores the account's document with `kinds`, as a sync head segment does.
    static func setSettings(in fixture: SummaryFixture, _ kinds: String) async throws {
        try await fixture.setGlobalAccountData("app.fabric.activity_lines", content: #"{"v":1,"kinds":\#(kinds)}"#)
    }

    /// Stores `room`'s document with `kinds`, as sync stores a room's account data.
    static func setConversation(_ room: RoomId, in fixture: SummaryFixture, _ kinds: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(Array(#"{"type":"app.fabric.activity_lines","content":{"v":1,"kinds":\#(kinds)}}"#.utf8)).root)
        _ = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try RoomAccountDataIngest.apply([event], room: room, account: SummaryFixture.me, in: &txn)
        }
    }
}
