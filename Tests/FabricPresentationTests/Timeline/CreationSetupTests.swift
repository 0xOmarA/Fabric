import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A new room's setup folds into its creation row, as Slack shows a new conversation by one row and a direct one by
/// none: the creator's own join and the settings, name and encryption the creator sends right after `m.room.create`
/// show nothing of their own; an invitation ends the setup, and every change after it shows as itself.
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

    /// A state event of `type` with `content` sent by `sender` (Alice by default), `offset` milliseconds after a fixed
    /// instant.
    static func state(_ id: String, type: String, key: String = "", content: String, from sender: String = "@alice:example.org", at offset: Int64) -> TestMessage {
        TestMessage(id, in: room, from: try! UserId(sender), type: type, extra: #","state_key":"\#(key)""#, content: content, at: 1_700_000_000_000 + offset)
    }
}
