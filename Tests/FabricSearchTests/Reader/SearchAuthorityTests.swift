import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

@testable import FabricSearch

/// The account store as the authority over every page (review of the sealed file layer, finding 6): a search file
/// with old pages put back must never show a deleted message, another version of an edited one, or a conversation
/// left or forgotten.
@Suite(.scratchDirectory)
struct SearchAuthorityTests {
    @Test func aRecoveryScanSkipsUnrelatedRangesButNeverHidesLaterEdits() async throws {
        let file = try await OpenedSearchFile.make()
        let room = TestIDs.room("rebuild")
        let events = (0..<4_130).map { i in
            TestEvent.text("m\(i)", i < 34 ? "violet" : "orchid", at: Int64(100 + i))
        }
        try await file.store.store(events, in: room, perTransaction: 60)
        await file.handle.prepareRecoveryRanges(for: file.salt, from: file.store.readers)
        let session = SearchSession(readers: file.store.readers, plaintext: file.store.plaintext, file: { file.handle })
        let query = SearchQuery(text: UserText("violet"), scope: .account, sequence: 1)
        guard case .page(let first) = try await session.firstPage(query), case .more(let cursor) = first.continuation,
            case .page(let second) = try await session.nextPage(query, after: cursor) else {
            Issue.record("missing second recovery page")
            await file.close()
            return
        }
        #expect((first.hits + second.hits).map(\.event) == events.prefix(34).reversed().map(\.id))

        let ranges = try #require(file.handle.recovery.withLock { $0 })
        try await file.store.write { _ throws(StoreFailure) in }
        #expect(try await file.store.read { snapshot throws(StoreFailure) in try ranges.current(in: snapshot) })

        // An edit alone keeps the totals unchanged. Its new word must still be found.
        let changed = events[4_110]
        try await file.store.edit(changed, with: .edit("edit", of: changed, body: "lavender", at: 9_999), in: room)
        let updated = SearchQuery(text: UserText("lavender"), scope: .account, sequence: 2)
        guard case .page(let after) = try await session.firstPage(updated) else {
            Issue.record("the recovery lookup was superseded")
            await file.close()
            return
        }
        #expect(after.hits.map(\.event) == [changed.id])
        #expect(try await file.store.read { snapshot throws(StoreFailure) in try !ranges.current(in: snapshot) })
        try await file.store.redact(events[0], in: room)
        #expect(try await file.store.searchAll("violet").count == 33)
        await file.close()
    }

    @Test func newestChecksCurrentRoomAccessWhileTheFileIsUnavailable() async throws {
        let store = try await SearchStore.make()
        let room = TestIDs.room("access")
        let event = TestEvent.text("m", "orchid", at: 42)
        try await store.store([event], in: room)
        #expect(try await store.search("orchid").hits.map(\.standing) == [.joined])
        try await store.setRoom(room, own: .left)
        #expect(try await store.search("orchid").hits.map(\.standing) == [.left])
        for membership in [OwnMembership.invited, .knocked] {
            try await store.setRoom(room, own: membership)
            #expect(try await store.search("orchid").hits.isEmpty)
        }
        try await store.setRoom(room, own: .joined)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.add(job: JobName(StoreSearchAuthority.forgetJob), item: Array(room.rawValue.utf8), priority: MarkPriority(0), in: &txn)
        }
        #expect(try await store.search("orchid").hits.isEmpty)
        await store.close()
    }

    @Test func theStoreJudgesEachHitByItsOwnRows() async throws {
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
        let missing = TestEvent.text("missing", "gone", at: 4_000)
        let inLeft = TestEvent.text("inleft", "budget left", at: 5_000)
        let inBanned = TestEvent.text("inbanned", "budget banned", at: 5_500)
        let inForgotten = TestEvent.text("inforgotten", "budget forgotten", at: 6_000)
        try await store.store([kept, edited, redacted], in: joined)
        try await store.store([inLeft], in: left)
        try await store.store([inBanned], in: banned)
        try await store.store([inForgotten], in: forgotten)
        try await store.edit(edited, with: TestEvent.edit("edit", of: edited, body: "budget after", at: 2_500), in: joined)
        try await store.redact(redacted, in: joined)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.add(job: JobName(StoreSearchAuthority.forgetJob), item: Array(forgotten.rawValue.utf8), priority: MarkPriority(0), in: &txn)
        }
        let records = [
            Self.record(kept, in: joined), Self.record(edited, in: joined), Self.record(redacted, in: joined), Self.record(missing, in: joined),
            Self.record(inLeft, in: left), Self.record(inBanned, in: banned), Self.record(inForgotten, in: forgotten), Self.record(kept, in: left),
        ]

        let answer = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }

        #expect(
            answer.standings == [
                .current, .withheld(.otherVersion), .withheld(.deleted), .withheld(.notKept),
                .shown(.left), .shown(.left),
                .withheld(.forgotten), .withheld(.otherConversation),
            ])
        #expect(answer.reads == 4 + 7)
        await store.close()
    }

    /// A record whose conversation is joined but whose event the store holds in another conversation is refused:
    /// a record page and a posting page from different files. Mistake caught: the conversation taken from the
    /// record alone.
    @Test func aRecordNamingAnotherConversationIsRefused() async throws {
        let store = try await SearchStore.make()
        let first = TestIDs.room("first")
        let second = TestIDs.room("second")
        try await store.setRoom(first, own: .joined)
        try await store.setRoom(second, own: .joined)
        let event = TestEvent.text("moved", "budget moved", at: 1_000)
        try await store.store([event], in: first)
        let records = [Self.record(event, in: second)]

        let answer = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }

        #expect(answer.standings == [.withheld(.otherConversation)])
        await store.close()
    }

    /// A stale record remains invisible during deletion, after completion and after rejoining.
    @Test func aForgottenConversationShowsNothingWhileAndAfterItIsDeleted() async throws {
        let store = try await SearchStore.make()
        let room = TestIDs.room("forgotten")
        try await store.setRoom(room, own: .joined)
        let held = TestEvent.text("held", "budget held", at: 1_000)
        let evicted = TestEvent.text("evicted", "budget evicted", at: 2_000)
        try await store.store([held, evicted], in: room)
        try await store.evict(evicted, in: room)
        try await store.setRoom(room, own: .left)
        let mark = Array(room.rawValue.utf8)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.add(job: JobName(StoreSearchAuthority.forgetJob), item: mark, priority: MarkPriority(0), in: &txn)
        }
        let records = [Self.record(held, in: room), Self.record(evicted, in: room)]
        let whileDeleting = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }
        try await store.evict(held, in: room)
        try await store.write { txn throws(StoreFailure) in
            try JobMarks.remove(job: JobName(StoreSearchAuthority.forgetJob), item: mark, in: &txn)
        }
        let afterDeletion = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: records, in: snapshot) }
        try await store.setRoom(room, own: .joined)
        let new = TestEvent.text("new", "budget after joining again", at: 9_000)
        try await store.store([new], in: room)
        let rejoined = records + [Self.record(new, in: room)]

        let afterRejoin = try await store.read { snapshot throws(StoreFailure) in try StoreSearchAuthority.standing(of: rejoined, in: snapshot) }

        #expect(whileDeleting.standings == [.withheld(.forgotten), .withheld(.forgotten)])
        #expect(afterDeletion.standings == [.withheld(.notKept), .withheld(.notKept)])
        #expect(afterRejoin.standings == [.withheld(.notKept), .withheld(.notKept), .current])
        await store.close()
    }

    /// The reader drops what the store refuses, says how many and why, fills the page again from the next matches,
    /// and counts the store's reads in the page's work. Mistake caught: a page that shows a refused hit, or one left
    /// short instead of filled again.
    @Test func refusedHitsAreDroppedCountedAndReplaced() throws {
        let fixture = try ReaderFixture()
        var events: [EventId] = []
        for index in 0..<10 {
            let key = try fixture.add("budget \(index)", daysAgo: Double(index))
            events.append(try #require(try fixture.file.record(key)).event)
        }
        let authority = StoreRefuses([events[1]: .deleted, events[3]: .notReadable])

        let newest = try fixture.page(Q.words("budget"), sort: .newest, pageSize: 5, authority: authority)
        let relevant = try fixture.page(Q.words("budget"), pageSize: 5, authority: authority)

        #expect(newest.texts == ["budget 0", "budget 2", "budget 4", "budget 5", "budget 6"])
        #expect(newest.withheld == [.deleted: 1, .notReadable: 1])
        #expect(Set(newest.refused.compactMap(\.event)) == [events[1], events[3]])
        #expect(newest.work.authorityReads == 5 + 5)
        #expect(relevant.texts == ["budget 0", "budget 2", "budget 4", "budget 5", "budget 6"])
        #expect(relevant.withheld == [.deleted: 1, .notReadable: 1])
    }

    @Test func shownHitsCarryTheStoresStanding() throws {
        let fixture = try ReaderFixture()
        let key = try fixture.add("budget left", daysAgo: 1)
        let left = try #require(try fixture.file.record(key)).event
        let page = try fixture.page(Q.words("budget"), sort: .newest, authority: StoreRefuses([:], shown: [left: .left]))
        #expect(page.hits.map(\.standing) == [.left])
    }

    @Test func refusedKeysStayOutOfLaterPages() throws {
        let fixture = try ReaderFixture()
        var events: [EventId] = []
        for index in 0..<12 {
            let key = try fixture.add("budget \(index)", daysAgo: Double(index))
            events.append(try #require(try fixture.file.record(key)).event)
        }
        let authority = StoreRefuses([events[2]: .otherVersion])

        let first = try fixture.page(Q.words("budget"), pageSize: 4, authority: authority)
        let second = try fixture.page(Q.words("budget"), cursor: first.next, pageSize: 4, authority: authority)

        #expect(first.texts == ["budget 0", "budget 1", "budget 3", "budget 4"])
        #expect(second.texts == ["budget 5", "budget 6", "budget 7", "budget 8"])
        #expect(authority.asked.filter { $0 == events[2] }.count == 1)
    }

    /// A key the index matches but whose record the search file does not hold (postings and records of different
    /// times) is withheld as `noRecord`. Mistake caught: a missing record passed over silently, so nothing marks the
    /// file for a rebuild.
    @Test func aMatchWithoutItsRecordIsWithheld() throws {
        let fixture = try ReaderFixture()
        let orphan = try fixture.add("budget orphan", daysAgo: 1)
        try fixture.add("budget kept", daysAgo: 2)
        try fixture.file.run("DELETE FROM search_record WHERE doc_id = ?", [.integer(orphan.rawValue)])

        let page = try fixture.page(Q.words("budget"), sort: .newest)

        #expect(page.texts == ["budget kept"])
        #expect(page.withheld == [.noRecord: 1])
    }

    private static func record(_ event: TestEvent, in room: RoomId) -> SearchRecord {
        SearchRecord(
            key: SearchDocKey(rawValue: event.timestamp << 16), event: event.id, room: room, sender: event.sender, threadRoot: nil,
            kinds: SearchMessageKinds([]), contentVersion: SearchStore.version(event.raw, decryption: []), text: UserText("budget"))
    }
}
