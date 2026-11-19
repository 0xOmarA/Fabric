import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A refused edit of the account's own documents never holds its document's lane (DC 13.2, C54). An edit of a document
/// Fabric writes for itself (the direct chats, the recent emoji, the accepted terms) leaves the lane in the transaction
/// that fails it, says nothing, and the document's next edit goes out; an edit of the person's setting stays failed with
/// the server's reason and is listed for the window (`RefusedDocumentEdits`), named by its setting, until the window
/// removes it. The server refuses every write with 403 `M_FORBIDDEN`.
@Suite(.serialized, .scratchDirectory)
struct RefusedDocumentEditTests {
    /// A conversation.
    static let room = try! RoomId("!room:example.org")
    /// Another person.
    static let bob = try! UserId("@bob:example.org")

    /// One edit of each document Fabric writes for itself.
    static let fabricsOwn: [SharedDocumentEdit] = [
        .direct(.add(bob, room)),
        .recentEmoji(.used(try! RecentEmoji("👍"))),
        .acceptedTerms(.accept(["https://identity.example.org/terms"])),
    ]

    /// One edit of each of the person's settings, with the setting the window names.
    static let persons: [(SharedDocumentEdit, RefusedSetting)] = [
        (.ignoredUsers(.add(bob)), .blockedPeople),
        (.invitePermission(.setDefaultAction(.block)), .invitations),
        (.imagePackRooms(.enable(room, StateKey(""))), .emojiAndStickerPacks),
        (.roomTags(room, .add(TagName(wireValue: "m.favourite"), nil)), .conversationSection(room)),
        (.identityServer(.use(try! IdentityServerURL(validating: "https://identity.example.org"))), .identityServer),
        (.activityLines(.set(.joinsAndLeaves, .hide)), .activityLines),
        (.roomActivityLines(room, .set([.joinsAndLeaves: .alwaysHide])), .conversationActivityLines(room)),
    ]

    /// A refused edit of a document Fabric keeps for itself leaves no failed intent, no echo and nothing for the window,
    /// and the document's next edit is written once the server takes writes again.
    @Test(arguments: fabricsOwn)
    func aRefusedEditOfFabricsOwnDocumentLeavesTheLaneSilently(_ edit: SharedDocumentEdit) async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        harness.server.refusesWrites = true
        let refused = try await harness.submit(edit)

        // Act
        _ = try await harness.run(refused)
        let gone = if case .noRow = try await harness.header(of: refused) { true } else { false }
        let listed = try await Self.listed(in: harness)
        let echoes = try await harness.echoRows()
        harness.server.refusesWrites = false
        let next = try await harness.submit(edit)
        let nextOutcome = try await harness.run(next)

        // Assert
        #expect(edit.isFabricsOwn)
        #expect(gone)
        #expect(listed.isEmpty)
        #expect(echoes == 0)
        #expect(nextOutcome == .succeeded)
    }

    /// A refused edit of the person's setting stays failed with the server's refusal and is listed for the window under
    /// its setting.
    @Test(arguments: zip(persons.map(\.0), persons.map(\.1)))
    func aRefusedEditOfThePersonsSettingWaitsForTheWindow(_ edit: SharedDocumentEdit, _ setting: RefusedSetting) async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        harness.server.refusesWrites = true
        let refused = try await harness.submit(edit)

        // Act
        let outcome = try await harness.run(refused)
        let listed = try await Self.listed(in: harness)

        // Assert
        #expect(!edit.isFabricsOwn)
        #expect(outcome == .failed(.rejected(Self.forbidden)))
        #expect(listed == [RefusedDocumentEdit(intent: refused, setting: setting, reason: .rejected(Self.forbidden))])
    }

    /// `M_FORBIDDEN`.
    static let forbidden = try! ErrorCode("M_FORBIDDEN")

    /// A room's state documents are not listed: they are the person's act in the room, which the room's forms follow.
    @Test func aRefusedEditOfARoomsStateIsNotASetting() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        try await harness.join(Self.room, state: try RoomEvents.baseRoom(in: Self.room))
        let path = SharedDocumentEditTests.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.topic"), stateKey: StateKey("")))
        harness.server.store(JSONObject(members: [JSONObject.Member(key: "topic", value: "old")]), at: path)
        harness.server.refusesWrites = true
        let refused = try await harness.submit(.topic(Self.room, .set("new")))

        // Act
        let outcome = try await harness.run(refused)
        let listed = try await Self.listed(in: harness)

        // Assert
        #expect(outcome == .failed(.rejected(Self.forbidden)))
        #expect(listed.isEmpty)
    }

    /// The refused edits the store lists.
    static func listed(in harness: DocumentHarness) async throws -> [RefusedDocumentEdit] {
        try await harness.readers.read { snapshot throws(StoreFailure) in try RefusedDocumentEdits.read(in: snapshot) }.value
    }
}
