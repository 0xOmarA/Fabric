import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

/// A stored server search page read back as hits by event ID (DC 14.9; CR-W6-14): every result the store holds and
/// lists is a hit, whether or not the local query can match it, with its text, its kind and the server's highlights,
/// under the local hits' visibility rules; and the rooms a server search names (CR-W6-15).
@Suite(.scratchDirectory)
struct ServerSearchHitTests {
    /// The room of every test.
    static let room = TestIDs.room("server")

    /// A result the server matched by stemming ("planning" for "plans") is not found by the local query, which needs
    /// every term as a substring, yet it is a hit of the page with its text, as a message, emphasising the server's
    /// highlights rather than the typed term.
    @Test func serverResultTheLocalIndexCannotMatchIsAHitWithTheServersHighlights() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let planning = TestEvent.text("planning", "planning session", at: 5_000)
        try await store.store([planning], in: Self.room)
        let local = try await store.search("plans").hits

        // Act
        let hits = try await store.serverHits(of: [planning], in: Self.room, highlights: ["planning"])

        // Assert
        #expect(local.isEmpty)
        #expect(hits.map(\.event) == [planning.id])
        #expect(hits.map(\.text) == [UserText("planning session")])
        #expect(hits.map(\.kind) == [.message])
        #expect(hits.map(\.emphasis) == [.serverHighlights([UserText("planning")])])
        await store.close()
    }

    /// The server searches `m.room.name` and `m.room.topic` (`search.md`), which the index never covers: a name change
    /// is a hit with the new name and a topic change one with the `text/plain` rendering of `m.topic`, each saying
    /// what it is.
    @Test func roomNameAndTopicServerResultsAreHitsWithTheirTextAndKind() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let name = TestEvent.roomName("name", "Budget planning", at: 7_000)
        let topic = TestEvent.roomTopic("topic", plain: "old budget topic", rich: "budget topic", at: 6_000)
        try await store.storeState(name, in: Self.room)
        try await store.storeState(topic, in: Self.room)
        let local = try await store.search("budget").hits

        // Act
        let hits = try await store.serverHits(of: [name, topic], in: Self.room, highlights: ["budget"])

        // Assert
        #expect(local.isEmpty)
        #expect(hits.map(\.event) == [name.id, topic.id])
        #expect(hits.map(\.text) == [UserText("Budget planning"), UserText("budget topic")])
        #expect(hits.map(\.kind) == [.roomNameChange, .roomTopicChange])
        await store.close()
    }

    /// A full page of twenty results none of which the local post-filter matches loses none of them: all twenty are
    /// hits, in the page's order.
    @Test func fullPageOfUnmatchableServerResultsLosesNone() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let events = (0..<ServerSearchRequest.resultLimit).map { TestEvent.text("stem\($0)", "planning round \($0)", at: Int64(9_000 - $0)) }
        try await store.store(events, in: Self.room)

        // Act
        let hits = try await store.serverHits(of: events, in: Self.room, highlights: ["planning"])

        // Assert
        #expect(ServerSearchRequest.resultLimit == 20)
        #expect(hits.map(\.event) == events.map(\.id))
        await store.close()
    }

    /// The local hits' rules hold for server hits: a redacted result, a result the store does not hold and an
    /// unknown state event are not listed; the readable result beside them is.
    @Test func redactedMissingAndOtherStateResultsAreNotHits() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let kept = TestEvent.text("kept", "budget kept", at: 4_000)
        let redacted = TestEvent.text("redacted", "budget redacted", at: 3_000)
        let missing = TestEvent.text("missing", "budget missing", at: 2_000)
        let avatar = TestEvent(id: TestIDs.event("avatar"), type: "m.room.avatar", timestamp: 1_000, content: ["url": "mxc://fabric.test/budget"])
        try await store.store([kept, redacted], in: Self.room)
        try await store.storeState(avatar, in: Self.room)
        try await store.redact(redacted, in: Self.room)

        // Act
        let hits = try await store.serverHits(of: [kept, redacted, missing, avatar], in: Self.room)

        // Assert
        #expect(hits.map(\.event) == [kept.id])
        await store.close()
    }

    /// An `m.server_notice` result outside the server-notices room is ignored, as every other surface ignores it, and
    /// listed once the room carries the `m.server_notice` tag (DC 14.2; `server_notices.md`).
    @Test func serverNoticeResultIsAHitOnlyInTheNoticesRoom() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let notice = TestEvent.notice("notice", "budget limit reached", at: 4_000)
        try await store.store([notice], in: Self.room)
        let untagged = try await store.serverHits(of: [notice], in: Self.room)

        // Act
        try await store.setTags(["m.server_notice"], of: Self.room)
        let tagged = try await store.serverHits(of: [notice], in: Self.room)

        // Assert
        #expect(untagged.isEmpty)
        #expect(tagged.map(\.event) == [notice.id])
        await store.close()
    }

    /// The server search names only confirmed unencrypted rooms whose history has gaps (`search.md`: the search does
    /// not include encrypted rooms): of three rooms with gaps, the encrypted one and the one of unknown encryption are
    /// left out of the account scope, of an explicit scope of all three, and of every local page's `serverRooms`, the
    /// rooms the offer follows.
    @Test func eligibleLeavesOutEncryptedAndUnknownEncryptionRooms() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let open = TestIDs.room("open")
        let encrypted = TestIDs.room("encrypted")
        let unknown = TestIDs.room("unknown")
        for (index, room) in [open, encrypted, unknown].enumerated() {
            try await store.store([TestEvent.text("m\(index)", "budget \(index)", at: Int64(1_000 + index))], in: room)
            try await store.setTop(.gap, of: room)
        }
        try await store.setEncryption(.unencrypted, of: open)
        try await store.setEncryption(.encrypted, of: encrypted)
        let all = SearchScope.rooms(try SearchRooms([open, encrypted, unknown]))

        // Act
        let account = try await store.eligibleRooms(in: .account)
        let scoped = try await store.eligibleRooms(in: all)
        let accountPage = try await store.search("budget").serverRooms
        let scopedPage = try await store.search("budget", scope: all).serverRooms

        // Assert
        #expect(account == [open])
        #expect(scoped == [open])
        #expect(accountPage == [open])
        #expect(scopedPage == [open])
        await store.close()
    }

    /// A room whose stored history reaches its start needs no server search, even unencrypted: its page names no room.
    @Test func roomWhoseHistoryReachesItsStartIsNotEligible() async throws {
        // Arrange
        let store = try await SearchStore.make()
        try await store.store([TestEvent.text("m", "budget", at: 1_000)], in: Self.room)
        try await store.setTop(.roomStart, of: Self.room)
        try await store.setEncryption(.unencrypted, of: Self.room)

        // Act
        let page = try await store.search("budget")

        // Assert
        #expect(page.hits.map(\.event) == [TestIDs.event("m")])
        #expect(page.serverRooms.isEmpty)
        await store.close()
    }
}
