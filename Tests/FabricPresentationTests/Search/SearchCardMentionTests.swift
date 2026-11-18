import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A search result's card reads its message's mentions as the drawn pills read them (owner report R14): the name the
/// store holds for the person, else their user ID, never the link text the sender wrapped them in, which the search
/// index keeps.
@MainActor
@Suite(.scratchDirectory)
struct SearchCardMentionTests {
    /// The room.
    nonisolated static let room = try! RoomId("!cards:example.org")

    /// Alice's message mentions Dana, known from a page of history, and Erin, unknown, each under the link text
    /// "Alice (IT)"; the index holds "Alice (IT) @dana:example.org and Alice (IT) @erin:example.org, done". The card
    /// reads "Dana Scully and @erin:example.org, done".
    @Test func aCardReadsMentionsAsThePillsDo() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Cards", members: [PresentationStore.alice])
        let dana = try UserId("@dana:example.org")
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(Self.room)
            try txn.execute(
                CardSeenProfileWrite.insert, Parameters(nid, try txn.intern(dana), Array(#"{"membership":"join","displayname":"Dana Scully"}"#.utf8)),
                effect: .changes([.membership: [.room(Self.room)]]))
        }
        try await store.sync([TestMessage("$card", in: Self.room, from: PresentationStore.alice, content: Hoisted.message, at: 1_700_000_100_000)])
        let describer = StoreSearchDescriber(
            readers: store.readers, own: PresentationStore.own, directory: DirectorySearch(readers: store.readers, damage: IgnoredDamage()),
            formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX")),
            locale: Locale(identifier: "en_US_POSIX"), title: { _ in "Cards" })
        let hit = SearchHit(
            event: try EventId("$card"), room: Self.room, key: SearchDocKey(rawValue: 1),
            text: UserText("Alice (IT) @dana:example.org and Alice (IT) @erin:example.org, done"), kind: .message, emphasis: .queryTerms)

        // Act
        let listing = await describer.listing(of: [hit], sources: [:], query: "done", scope: .everywhere, now: Date(timeIntervalSince1970: 1_700_000_200))
        await store.release()

        // Assert
        #expect(listing.cards.map { $0.hit.text.revealForDisplay() } == ["Dana Scully and @erin:example.org, done"])
    }
}

/// The message of this file's test, whose links hold `//`, kept outside the test body.
private enum Hoisted {
    /// Alice's message: Dana and Erin, each under the link text "Alice (IT)".
    static let message = #"""
        {"msgtype":"m.text","body":"Alice (IT) and Alice (IT), done","format":"org.matrix.custom.html",\#
        "formatted_body":"<a href=\"https://matrix.to/#/@dana:example.org\">Alice (IT)</a> and <a href=\"https://matrix.to/#/@erin:example.org\">Alice (IT)</a>, done"}
        """#
}

/// Writes a member event stored for display, as a page's settlement does.
private enum CardSeenProfileWrite: StoreStatement {
    /// The row.
    case insert

    /// Room, person, content.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
