import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// `m.server_notice` messages in local search (DC 14.2, 14.5; CR-W6-15; `server_notices.md`: such a message outside
/// the server-notices room "must be ignored by clients"): the index keeps the notice's text and records that it is a
/// notice, through the one classification apply, rebuild and back-fill share, and the query hides it in any room
/// whose stored `m.tag` lacks `m.server_notice`, so tagging or untagging the room changes the results with no
/// re-indexing.
@Suite(.scratchDirectory)
struct ServerNoticeSearchTests {
    /// The room of every test.
    static let room = TestIDs.room("notices")

    /// A clear and a decrypted notice holding the term in a room without the tag are on no page, while an ordinary
    /// message with the same term in the same room is listed.
    @Test func serverNoticeOutsideNoticeRoomIsNeverListed() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let clear = TestEvent.notice("clear", "quota warning", at: 3_000)
        let sealed = TestEvent.encrypted("sealed", at: 2_000)
        let ordinary = TestEvent.text("ordinary", "quota warning", at: 1_000)
        try await store.store([clear, sealed, ordinary], in: Self.room)
        try await store.decrypt(sealed, in: Self.room, content: TestEvent.noticeContent("quota warning"))
        try await store.setTags(["m.favourite"], of: Self.room)

        // Act
        let hits = try await store.searchAll("quota")

        // Assert
        #expect(hits.map(\.event) == [ordinary.id])
        await store.close()
    }

    /// Tagging the room `m.server_notice` lists its notices at the next query, with no index work in between (the
    /// index rows stay as they were); removing the tag hides them again.
    @Test func taggingTheNoticeRoomListsItsNoticesWithoutReindexing() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let notice = TestEvent.notice("notice", "quota reached", at: 2_000)
        try await store.store([notice], in: Self.room)
        let before = try await IndexRows.read(store, room: Self.room)
        let untagged = try await store.searchAll("quota")

        // Act
        try await store.setTags(["m.server_notice"], of: Self.room)
        let tagged = try await store.searchAll("quota")
        let rowsWhileTagged = try await IndexRows.read(store, room: Self.room)
        try await store.setTags([], of: Self.room)
        let untaggedAgain = try await store.searchAll("quota")

        // Assert
        #expect(untagged.isEmpty)
        #expect(tagged.map(\.event) == [notice.id])
        #expect(rowsWhileTagged == before)
        #expect(untaggedAgain.isEmpty)
        await store.close()
    }

    /// Hidden notices take no place on a page: with 40 hidden notices newer than 30 matching messages, the first page
    /// still holds all 30 messages.
    @Test func hiddenNoticesDoNotShortenAPage() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let messages = (0..<30).map { TestEvent.text("m\($0)", "quota note \($0)", at: Int64(1_000 + $0)) }
        let notices = (0..<40).map { TestEvent.notice("n\($0)", "quota notice \($0)", at: Int64(5_000 + $0)) }
        try await store.store(messages + notices, in: Self.room, perTransaction: 35)
        _ = try await store.drain()

        // Act
        let page = try await store.search("quota")

        // Assert
        #expect(SearchSession.pageSize == 30)
        #expect(page.hits.count == 30)
        #expect(Set(page.hits.map(\.event)) == Set(messages.map(\.id)))
        await store.close()
    }

    /// The message index's rebuild classifies every stored event again through the same path: the notice it indexes
    /// once more is still hidden outside the notices room and still listed inside it.
    @Test func rebuildKeepsTheServerNoticeMark() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let notice = TestEvent.notice("notice", "quota after rebuild", at: 2_000)
        let ordinary = TestEvent.text("ordinary", "quota after rebuild", at: 1_000)
        try await store.store([notice, ordinary], in: Self.room)
        try await store.write { txn throws(StoreFailure) in try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn) }

        // Act
        let chunks = try await store.drain()
        let hidden = try await store.searchAll("quota")
        try await store.setTags(["m.server_notice"], of: Self.room)
        let listed = try await store.searchAll("quota")

        // Assert
        #expect(chunks.contains(SearchVerificationJob.name))
        #expect(hidden.map(\.event) == [ordinary.id])
        #expect(listed.map(\.event) == [notice.id, ordinary.id])
        await store.close()
    }

    /// A store a version 1 build indexed holds its notices as plain messages; the version 1 to 2 step gives every
    /// document the `message` kind and requests the message index's rebuild, so the notice is listed until that
    /// rebuild runs and hidden outside the notices room once it has (DC 14.2, 14.8; CR-W6-15). The version 2 to 3 step
    /// follows it in the same upgrade.
    @Test func upgradedVersionOneStoreHidesItsNoticesAfterTheRequestedRebuild() async throws {
        // Arrange
        let original = try await SearchStore.make()
        let notice = TestEvent.notice("notice", "quota upgraded", at: 2_000)
        let ordinary = TestEvent.text("ordinary", "quota upgraded", at: 1_000)
        try await original.store([notice, ordinary], in: Self.room)
        _ = try await original.drain()
        await original.close()
        try StoreSurgery.downgradeSearchToVersionOne(original.location)
        let store = try await SearchStore.open(root: original.root, plaintext: original.plaintext)
        let migrator = Migrator(modules: try SearchStore.modules(), dataMigrations: .empty, profile: .host)

        // Act
        let report = try await migrator.runPendingSteps(writer: store.writer, context: SearchStore.context, trace: TraceID.random())
        let requested = try await store.read { snapshot throws(StoreFailure) in try SearchVerificationJob.requestedRebuilds(in: snapshot) }
        let beforeRebuild = try await store.searchAll("quota")
        let chunks = try await store.drain()
        let afterRebuild = try await store.searchAll("quota")

        // Assert
        #expect(report.applied.map(\.kind) == [.stepped(from: .first, .schemaOnly), .stepped(from: .second, .schemaOnly)])
        #expect(requested == [.messageIndex])
        #expect(beforeRebuild.map(\.event) == [notice.id, ordinary.id])
        #expect(chunks.contains(SearchVerificationJob.name))
        #expect(afterRebuild.map(\.event) == [ordinary.id])
        await store.close()
    }
}
