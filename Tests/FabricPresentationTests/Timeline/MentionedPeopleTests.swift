import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A window names the people its messages mention, read with its rows from what the store holds (owner report R14: a
/// mention of a person showed their Matrix ID until one of their own messages was shown): the room's members, then the
/// member events stored from pages, searches and lookups; a person the store knows nothing of has no name.
@MainActor
@Suite(.scratchDirectory)
struct MentionedPeopleTests {
    /// The room.
    nonisolated static let room = try! RoomId("!mentions:example.org")

    /// Alice's message mentions Dana by a percent-encoded matrix.to link, Gus by a `matrix:u/` link and Frank in
    /// `m.mentions` alone, each known only from a page, and Erin, whom the store knows nothing of; Bob's message
    /// mentions Alice, a member named "Alice". None of them sent a message the window shows but Alice: the window names
    /// Dana, Gus, Frank and Alice, and not Erin.
    @Test func theWindowNamesEveryMentionedPersonTheStoreHolds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Mentions", members: [PresentationStore.alice, PresentationStore.bob])
        try await Self.see(["@dana:example.org": "Dana Scully", "@gus:example.org": "Gus Grissom", "@frank:example.org": "Frank Poole"], in: store)
        try await store.sync([
            TestMessage("$m1", in: Self.room, from: PresentationStore.alice, content: Hoisted.alicesMessage, at: 1_700_000_100_000),
            TestMessage("$m2", in: Self.room, from: PresentationStore.bob, content: Hoisted.bobsMessage, at: 1_700_000_200_000),
        ])
        let frames = TestFrames()

        // Act
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, events: RecordingFetches()), room: Self.room, thread: .main)
        await frames.run { timeline.statistics.applications == 1 }
        let names = timeline.content.mentionedNames.mapValues { $0.revealForDisplay() }
        let aliceShown = timeline.rows.compactMap { row -> String? in
            if case .message(let message) = row.content, message.header.sender == PresentationStore.alice, case .named(let name) = message.header.senderLabel {
                name.revealForDisplay()
            } else {
                nil
            }
        }.first
        await store.release()

        // Assert
        #expect(
            names == [
                try UserId("@dana:example.org"): "Dana Scully", try UserId("@gus:example.org"): "Gus Grissom", try UserId("@frank:example.org"): "Frank Poole",
                PresentationStore.alice: try #require(aliceShown),
            ])
    }

    /// Stores each of `people` as a member event a page of history carried, with their names.
    static func see(_ people: [String: String], in store: PresentationStore) async throws {
        let entries = try people.map { (try UserId($0.key), Array(#"{"membership":"join","displayname":"\#($0.value)"}"#.utf8)) }
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(Self.room)
            for (user, content) in entries {
                try txn.execute(MentionedSeenProfileWrite.insert, Parameters(nid, try txn.intern(user), content), effect: .changes([.membership: [.room(Self.room)]]))
            }
        }
    }
}

/// The messages of this file's test, whose links hold `//`, kept outside the test body.
private enum Hoisted {
    /// Alice's message: Dana by a percent-encoded matrix.to link, Gus by a `matrix:u/` link, Erin by a matrix.to link,
    /// and Frank in `m.mentions` alone.
    static let alicesMessage = #"""
        {"msgtype":"m.text","body":"Dana, Gus, Erin","format":"org.matrix.custom.html",\#
        "formatted_body":"<a href=\"https://matrix.to/#/%40dana%3Aexample.org\">Dana</a>, <a href=\"matrix:u/gus:example.org\">Gus</a>, <a href=\"https://matrix.to/#/@erin:example.org\">Erin</a>",\#
        "m.mentions":{"user_ids":["@frank:example.org"]}}
        """#
    /// Bob's message: Alice by a matrix.to link.
    static let bobsMessage = #"""
        {"msgtype":"m.text","body":"Alice","format":"org.matrix.custom.html",\#
        "formatted_body":"<a href=\"https://matrix.to/#/@alice:example.org\">Alice</a>"}
        """#
}

/// Writes a member event stored for display, as a page's settlement does.
private enum MentionedSeenProfileWrite: StoreStatement {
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
