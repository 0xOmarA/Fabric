import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A new room's setup folds into its creation row, as Slack shows a new channel by one row and a DM by none: the
/// creator's own join and the settings, name and encryption the creator sends right after `m.room.create` show nothing
/// of their own; an invitation ends the setup of a room, and every change after it shows as itself. A direct
/// conversation's creation and opening memberships show nothing.
@MainActor
@Suite(.scratchDirectory)
struct CreationSetupTests {
    /// The room.
    static let room = try! RoomId("!setup:example.org")

    /// The creator's join, join rules, history visibility, encryption and name fold into the creation row; the invitation
    /// that follows, the first message and a later name change by the creator each show.
    @Test func creatorsSetupFoldsIntoTheCreationRow() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Setup", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$rules", type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 3),
            Self.state("$history", type: "m.room.history_visibility", content: #"{"history_visibility":"shared"}"#, at: 4),
            Self.state("$encryption", type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: 5),
            Self.state("$name", type: "m.room.name", content: #"{"name":"Setup"}"#, at: 6),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 7),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_008),
            Self.state("$rename", type: "m.room.name", content: #"{"name":"Setup, renamed"}"#, at: 9),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.events
        await store.release()

        // Assert
        #expect(shown.contains("$create"))
        for folded in ["$join", "$rules", "$history", "$encryption", "$name"] {
            #expect(!shown.contains(folded), "\(folded) shows")
        }
        #expect(shown.contains("$invite"))
        #expect(shown.contains("$hello"))
        #expect(shown.contains("$rename"))
    }

    /// A change someone else makes right after the creation is no setup: it shows, and the creator's changes after it
    /// show too.
    @Test func anotherPersonsChangeEndsTheSetup() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Setup", members: [PresentationStore.alice])
        try await store.sync([
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$bobName", type: "m.room.name", content: #"{"name":"Bob's"}"#, from: "@bob:example.org", at: 2),
            Self.state("$rules", type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#, at: 3),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.events
        await store.release()

        // Assert
        #expect(shown.contains("$create"))
        #expect(shown.contains("$bobName"))
        #expect(shown.contains("$rules"))
    }

    /// A direct conversation opens on the intro alone, as Slack's DMs do: its creation row, the creator's setup, the
    /// invitation, the other person's join and the names both take show nothing; the first message shows, and so does a
    /// membership change after it. The same rows in a room that is not direct show the creation and fold the invitation and joins into one run.
    @Test func directConversationOpensOnTheIntroAlone() async throws {
        // Arrange
        let opening = [
            Self.state("$create", type: "m.room.create", content: #"{"room_version":"11"}"#, at: 1),
            Self.state("$join", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice"}"#, at: 2),
            Self.state("$encryption", type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, at: 3),
            Self.state("$invite", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"invite"}"#, at: 4),
            Self.state("$meJoin", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join"}"#, from: "@me:example.org", at: 5),
            Self.state("$meName", type: "m.room.member", key: "@me:example.org", content: #"{"membership":"join","displayname":"Me"}"#, from: "@me:example.org", at: 6),
            TestMessage("$hello", in: Self.room, body: "hello", at: 1_700_000_000_007),
            Self.state("$aliceName", type: "m.room.member", key: "@alice:example.org", content: #"{"membership":"join","displayname":"Alice C"}"#, at: 8),
        ]
        let direct = try await PresentationStore.make()
        try await direct.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await direct.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!setup:example.org"]}"#)
        try await direct.sync(opening)
        let plain = try await PresentationStore.make()
        try await plain.join(Self.room, name: "Alice", members: [PresentationStore.alice])
        try await plain.sync(opening)

        // Act
        let directShown = await TimelineProbe.open(direct, room: Self.room).rows
        let plainShown = await TimelineProbe.open(plain, room: Self.room).rows
        await direct.release()
        await plain.release()

        // Assert
        #expect(Self.events(of: directShown) == ["$hello", "$aliceName"])
        #expect(!directShown.contains { if case .collapsedRun = $0.content { true } else { false } })
        #expect(Self.events(of: plainShown) == ["$create", "$hello", "$aliceName"])
        #expect(plainShown.contains { if case .collapsedRun = $0.content { true } else { false } })
    }

    /// The event IDs of `rows`' event rows, in order.
    static func events(of rows: [TimelineItem]) -> [String] {
        rows.compactMap { row -> String? in
            if case .item(.event(let event)) = row.id { event.rawValue } else { nil }
        }
    }

    /// A state event of `type` with `content` sent by `sender` (Alice by default), `offset` milliseconds after a fixed
    /// instant.
    static func state(_ id: String, type: String, key: String = "", content: String, from sender: String = "@alice:example.org", at offset: Int64) -> TestMessage {
        TestMessage(id, in: room, from: try! UserId(sender), type: type, extra: #","state_key":"\#(key)""#, content: content, at: 1_700_000_000_000 + offset)
    }
}
