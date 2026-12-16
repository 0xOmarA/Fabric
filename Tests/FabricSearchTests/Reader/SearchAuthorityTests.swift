import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The account store as the authority over every page (review of the sealed file layer, finding 6): a search file
/// with old pages put back must never show a deleted message, another version of an edited one, or a conversation
/// left or forgotten.
@Suite(.scratchDirectory)
struct SearchAuthorityTests {
    /// The store's reads say, per hit: current; another version after an edit; deleted after a redaction; for an
    /// event row eviction deleted, shown only when `search_kept` holds a `current` row in the record's conversation at
    /// the record's version, refused when it holds none, another version, a `replaced` row or another conversation;
    /// shown and marked left for a conversation left or banned from (its history is still shown); forgotten for one
    /// whose history waits to be deleted; another conversation when the record names the wrong one. One read per
    /// conversation and one per hit in a readable one. Mistake caught: a check that reads only the conversation, or
    /// only whether the event exists, or hides left or banned conversations.
    @Test func theStoreJudgesEachHitByItsOwnRows() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let joined = TestIDs.room("joined")
        let left = TestIDs.room("left")
        let banned = TestIDs.room("banned")
        let forgotten = TestIDs.room("forgotten")
        try await store.setRoom(joined, own: .joined)
        try await store.setRoom(left, own: .left)
        try await store.setRoom(banned, own: .banned)
        try await store.setRoom(forgotten, own: .joined)
        let kept = TestEvent.text("kept", "budget kept", at: 1_000)
        let edited = TestEvent.text("edited", "budget before", at: 2_000)
        let redacted = TestEvent.text("redacted", "budget secret", at: 3_000)
        let evicted = TestEvent.text("evicted", "budget old", at: 4_000)
        let unkept = TestEvent.text("unkept", "budget unkept", at: 4_100)
        let otherKept = TestEvent.text("otherkept", "budget other", at: 4_200)
        let replaced = TestEvent.text("replaced", "budget replaced", at: 4_300)
        let elsewhere = TestEvent.text("elsewhere", "budget elsewhere", at: 4_400)
        let inLeft = TestEvent.text("inleft", "budget left", at: 5_000)
        let inBanned = TestEvent.text("inbanned", "budget banned", at: 5_500)
        let inForgotten = TestEvent.text("inforgotten", "budget forgotten", at: 6_000)
        try await store.store([kept, edited, redacted, evicted, unkept, otherKept, replaced, elsewhere], in: joined)
        try await store.store([inLeft], in: left)
        try await store.store([inBanned], in: banned)
        try await store.store([inForgotten], in: forgotten)
        try await store.edit(edited, with: TestEvent.edit("edit", of: edited, body: "budget after", at: 2_500), in: joined)
        try await store.redact(redacted, in: joined)
        try await store.evict([evicted, unkept, otherKept, replaced, elsewhere], in: joined)
        try await Self.keep(evicted, in: joined, version: SearchStore.version(evicted.raw, decryption: []), state: .current, on: store)
        try await Self.keep(otherKept, in: joined, version: [9, 9], state: .current, on: store)
        try await Self.keep(replaced, in: joined, version: SearchStore.version(replaced.raw, decryption: []), state: .replaced, on: store)
        try await Self.keep(elsewhere, in: left, version: SearchStore.version(elsewhere.raw, decryption: []), state: .current, on: store)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.add(job: JobName(StoreSearchAuthority.forgetJob), item: Array(forgotten.rawValue.utf8), priority: MarkPriority(0), in: &txn)
        }
        let records = [
            Self.record(kept, in: joined), Self.record(edited, in: joined), Self.record(redacted, in: joined), Self.record(evicted, in: joined),
            Self.record(unkept, in: joined), Self.record(otherKept, in: joined), Self.record(replaced, in: joined), Self.record(elsewhere, in: joined),
            Self.record(inLeft, in: left), Self.record(inBanned, in: banned), Self.record(inForgotten, in: forgotten), Self.record(kept, in: left),
        ]

        // Act
        let answer = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }

        // Assert
        #expect(
            answer.standings == [
                .current, .withheld(.otherVersion), .withheld(.deleted), .evicted, .withheld(.notKept), .withheld(.notKept), .withheld(.notKept),
                .withheld(.notKept),
                .shown(MessageHitStanding(conversation: .left, event: .held)), .shown(MessageHitStanding(conversation: .left, event: .held)),
                .withheld(.forgotten), .withheld(.otherConversation),
            ])
        #expect(answer.reads == 4 + 11 + 5)
        await store.close()
    }

    /// A record whose conversation is joined but whose event the store holds in another conversation is refused:
    /// a record page and a posting page from different files. Mistake caught: the conversation taken from the
    /// record alone.
    @Test func aRecordNamingAnotherConversationIsRefused() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let first = TestIDs.room("first")
        let second = TestIDs.room("second")
        try await store.setRoom(first, own: .joined)
        try await store.setRoom(second, own: .joined)
        let event = TestEvent.text("moved", "budget moved", at: 1_000)
        try await store.store([event], in: first)
        let records = [Self.record(event, in: second)]

        // Act
        let answer = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }

        // Assert
        #expect(answer.standings == [.withheld(.otherConversation)])
        await store.close()
    }

    /// A forgotten conversation shows nothing at either half of its forgetting (the store's author, 2026-11-17).
    /// While the deletion runs, the compaction job's forget mark withholds every hit, held or evicted. Once it has
    /// finished, the mark, the event rows and the `search_kept` rows are gone, so an old record finds neither and is
    /// refused, even after the person joins again; a message stored after the rejoin is vouched for by its event row.
    /// Mistake caught: an evicted hit shown while the mark stands, or after it, when the store keeps nothing for it.
    @Test func aForgottenConversationShowsNothingWhileAndAfterItIsDeleted() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("forgotten")
        try await store.setRoom(room, own: .joined)
        let held = TestEvent.text("held", "budget held", at: 1_000)
        let evicted = TestEvent.text("evicted", "budget evicted", at: 2_000)
        try await store.store([held, evicted], in: room)
        try await store.evict(evicted, in: room)
        try await Self.keep(evicted, in: room, version: SearchStore.version(evicted.raw, decryption: []), state: .current, on: store)
        try await store.setRoom(room, own: .left)
        let mark = Array(room.rawValue.utf8)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.add(job: JobName(StoreSearchAuthority.forgetJob), item: mark, priority: MarkPriority(0), in: &txn)
        }
        let records = [Self.record(held, in: room), Self.record(evicted, in: room)]
        let whileDeleting = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }
        try await store.evict(held, in: room)
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(KeptRoomDelete.deleteRoom, try txn.intern(room), effect: .bookkeeping)
            try JobMarks.remove(job: JobName(StoreSearchAuthority.forgetJob), item: mark, in: &txn)
        }
        let afterDeletion = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }
        try await store.setRoom(room, own: .joined)
        let new = TestEvent.text("new", "budget after joining again", at: 9_000)
        try await store.store([new], in: room)
        let rejoined = records + [Self.record(new, in: room)]

        // Act
        let afterRejoin = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: rejoined, in: snapshot) }

        // Assert
        #expect(whileDeleting.standings == [.withheld(.forgotten), .withheld(.forgotten)])
        #expect(afterDeletion.standings == [.withheld(.notKept), .withheld(.notKept)])
        #expect(afterRejoin.standings == [.withheld(.notKept), .withheld(.notKept), .current])
        await store.close()
    }

    /// The reader drops what the store refuses, says how many and why, fills the page again from the next matches,
    /// and counts the store's reads in the page's work. Mistake caught: a page that shows a refused hit, or one left
    /// short instead of filled again.
    @Test func refusedHitsAreDroppedCountedAndReplaced() throws {
        // Arrange
        let fixture = try ReaderFixture()
        var events: [EventId] = []
        for index in 0..<10 {
            let key = try fixture.add("budget \(index)", daysAgo: Double(index))
            events.append(try #require(try fixture.file.record(key)).event)
        }
        let authority = StoreRefuses([events[1]: .deleted, events[3]: .notReadable])

        // Act
        let newest = try fixture.page(Q.words("budget"), sort: .newest, pageSize: 5, authority: authority)
        let relevant = try fixture.page(Q.words("budget"), pageSize: 5, authority: authority)

        // Assert
        #expect(newest.texts == ["budget 0", "budget 2", "budget 4", "budget 5", "budget 6"])
        #expect(newest.withheld == [.deleted: 1, .notReadable: 1])
        #expect(Set(newest.refused.compactMap(\.event)) == [events[1], events[3]])
        #expect(newest.work.authorityReads == 5 + 5)
        #expect(relevant.texts == ["budget 0", "budget 2", "budget 4", "budget 5", "budget 6"])
        #expect(relevant.withheld == [.deleted: 1, .notReadable: 1])
    }

    /// A hit the store lets through carries what it said: a left conversation's hit is shown and says it was left,
    /// an evicted one says its card comes from the record. Mistake caught: the standing dropped between the store's
    /// answer and the page.
    @Test func shownHitsCarryTheStoresStanding() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let leftKey = try fixture.add("budget left", daysAgo: 1)
        let evictedKey = try fixture.add("budget evicted", daysAgo: 2)
        let left = try #require(try fixture.file.record(leftKey)).event
        let evicted = try #require(try fixture.file.record(evictedKey)).event
        let leftStanding = MessageHitStanding(conversation: .left, event: .held)
        let evictedStanding = MessageHitStanding(conversation: .joined, event: .evicted)
        let authority = StoreRefuses([:], shown: [left: leftStanding, evicted: evictedStanding])

        // Act
        let page = try fixture.page(Q.words("budget"), sort: .newest, authority: authority)

        // Assert
        #expect(page.hits.map(\.standing) == [leftStanding, evictedStanding])
        #expect(page.withheld.isEmpty)
    }

    /// The keys refused on one Most Relevant page travel in its cursor: later pages neither show them nor ask the
    /// store about them again. Mistake caught: a refused hit shown on the next page.
    @Test func refusedKeysStayOutOfLaterPages() throws {
        // Arrange
        let fixture = try ReaderFixture()
        var events: [EventId] = []
        for index in 0..<12 {
            let key = try fixture.add("budget \(index)", daysAgo: Double(index))
            events.append(try #require(try fixture.file.record(key)).event)
        }
        let authority = StoreRefuses([events[2]: .otherVersion])

        // Act
        let first = try fixture.page(Q.words("budget"), pageSize: 4, authority: authority)
        let second = try fixture.page(Q.words("budget"), cursor: first.next, pageSize: 4, authority: authority)

        // Assert
        #expect(first.texts == ["budget 0", "budget 1", "budget 3", "budget 4"])
        #expect(second.texts == ["budget 5", "budget 6", "budget 7", "budget 8"])
        #expect(authority.asked.filter { $0 == events[2] }.count == 1)
    }

    /// A key the index matches but whose record the search file does not hold (postings and records of different
    /// times) is withheld as `noRecord`. Mistake caught: a missing record passed over silently, so nothing marks the
    /// file for a rebuild.
    @Test func aMatchWithoutItsRecordIsWithheld() throws {
        // Arrange
        let fixture = try ReaderFixture()
        let orphan = try fixture.add("budget orphan", daysAgo: 1)
        try fixture.add("budget kept", daysAgo: 2)
        try fixture.file.run("DELETE FROM search_record WHERE doc_id = ?", [.integer(orphan.rawValue)])

        // Act
        let page = try fixture.page(Q.words("budget"), sort: .newest)

        // Assert
        #expect(page.texts == ["budget kept"])
        #expect(page.withheld == [.noRecord: 1])
    }

    /// Writes the store's kept word on `event`, as eviction or the relations path would.
    private static func keep(_ event: TestEvent, in room: RoomId, version: [UInt8], state: SearchKeptState, on store: SearchStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(
                KeptRowWrite.insert, Parameters(SearchModule.keptKey(of: event.id), roomNid, SearchModule.keptVersion(version), state.rawValue),
                effect: .bookkeeping)
        }
    }

    /// The search record of `event` in `room` as the writer would make it from the stored bytes.
    private static func record(_ event: TestEvent, in room: RoomId) -> SearchRecord {
        SearchRecord(
            key: SearchDocKey(rawValue: event.timestamp << 16), event: event.id, room: room, sender: event.sender, threadRoot: nil,
            kinds: SearchMessageKinds([]), contentVersion: SearchStore.version(event.raw, decryption: []), text: UserText("budget"))
    }
}

/// Writes one `search_kept` row.
enum KeptRowWrite: StoreStatement {
    /// One row.
    case insert

    /// The key, the conversation, the version, the state.
    typealias Bindings = Parameters<[UInt8], RoomNid, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO search_kept (event_key, room_nid, content_version, state) VALUES (?, ?, ?, ?)" }
    /// The search module's table.
    var module: SchemaModuleID { .search }
}

/// Deletes a conversation's `search_kept` rows, as finishing a forget does.
enum KeptRoomDelete: StoreStatement {
    /// Every row of one conversation.
    case deleteRoom

    /// The conversation.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM search_kept WHERE room_nid = ?" }
    /// The search module's table.
    var module: SchemaModuleID { .search }
}
