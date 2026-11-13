import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The composer's `@` and `#` completions through the production composition (R027; `mentions.md` 57 to 77, push rules
/// `.m.rule.is_user_mention` and `.m.rule.is_room_mention`): typing a trigger shows the room's members, `@room` only when
/// the account's power reaches `notifications.room`, and joined rooms by alias; choosing one inserts a pill, so the sent
/// message's `m.mentions` names the member (or the room) and its formatted body links them. Before, `@` and `#` had no
/// source and a typed mention went out with an empty `m.mentions`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionSuggestionCompositionTests {
    /// The general room's canonical alias.
    nonisolated static let general = try! RoomAlias("#general:fabric.test")

    /// Types `text` into the shown room's composer and settles the scene until its completion answered, so a completion
    /// that never ends fails at rest.
    static func type(_ text: String, in open: OpenWindow) async throws -> ComposerController {
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        await open.scene.settled { await composer.autocompleteSettled() }
        return composer
    }

    /// Accepts the selected suggestion, sends the composer, settles the scene until the send ended (a send that never ends
    /// fails at rest) and returns the send the account recorded.
    static func acceptAndSend(_ composer: ComposerController, in open: OpenWindow, room: RoomId) async -> OutgoingItem? {
        composer.composer(composer.textView, popupCommand: .accept)
        composer.send()
        await open.scene.settled { await composer.sendsSettled() }
        return await ThreadComposerCompositionTests.outgoing(in: open, room: room) { _ in true }
    }

    /// "@Ali" offers Alice by her name; choosing her and sending records `m.mentions.user_ids` with her alone and a
    /// formatted body linking her matrix.to address under her name.
    @Test func sentMentionHasMentionsAndMatrixToLink() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        let room = open.rooms[0]
        await open.openRoom(room)

        // Act
        let composer = try await Self.type("@Ali", in: open)
        let offered = composer.suggestions.map(\.title)
        let sent = await Self.acceptAndSend(composer, in: open, room: room)
        await open.close()

        // Assert
        #expect(offered == ["Alice"])
        #expect(sent?.content["m.mentions"] == ["user_ids": ["@alice:fabric.test"]])
        guard case .string(let html)? = sent?.content["formatted_body"], let link = MentionTarget.user(AppScene.alice).matrixToURL else {
            Issue.record("the mention has no formatted body")
            return
        }
        #expect(html.contains(#"<a href="\#(link)">Alice</a>"#))
    }

    /// ":tad" offers `:tada:` first, drawn with its emoji (C58, Slack's `message-actions/060`), and a member row carries
    /// the person's avatar and user ID; choosing the emoji puts the emoji itself in the message (with the space every
    /// accepted suggestion takes), which is sent as the text "🎉", never as ":tada:".
    @Test func emojiCompletionInsertsTheEmojiItself() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        let room = open.rooms[0]
        await open.openRoom(room)
        let member = try await Self.type("@Ali", in: open).suggestions.first
        let composer = try #require(open.window.pane.composer)
        composer.textView.selectAll(nil)
        composer.textView.deleteBackward(nil)

        // Act
        let offered = try await Self.type("party :tad", in: open).suggestions.first
        let sent = await Self.acceptAndSend(composer, in: open, room: room)
        await open.close()

        // Assert
        #expect(member?.leading == .person(userID: AppScene.alice.rawValue) && member?.detail == AppScene.alice.rawValue)
        #expect(offered == AutocompleteSuggestion(title: ":tada:", insertion: .text("🎉"), leading: .emoji("🎉")))
        #expect(sent?.content["body"] == "party 🎉" || sent?.content["body"] == "party 🎉 ", "\(String(describing: sent?.content["body"]))")
    }

    /// `@room` is offered where the account's power reaches `notifications.room` and not where it does not; chosen, it
    /// sends `m.mentions.room` true.
    @Test func roomMentionOfferedOnlyWithPermission() async throws {
        // Arrange
        let allowed = SceneState(type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":50,"@alice:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [allowed]])
        await open.openRoom(open.rooms[1])
        let withoutPower = try await Self.type("@ro", in: open).suggestions.map(\.title)
        await open.openRoom(open.rooms[0])

        // Act
        let composer = try await Self.type("@ro", in: open)
        let withPower = composer.suggestions.map(\.title)
        let sent = await Self.acceptAndSend(composer, in: open, room: open.rooms[0])
        await open.close()

        // Assert
        #expect(!withoutPower.contains("@room"))
        #expect(withPower == ["@room"])
        #expect(sent?.content["m.mentions"] == ["room": true])
    }

    /// "#lob" offers the room whose alternative alias is `#lobby`, named by its canonical alias; chosen and sent, the
    /// formatted body links the canonical alias.
    @Test func hashSuggestionInsertsTheCanonicalAliasLink() async throws {
        // Arrange
        let aliases = SceneState(
            type: "m.room.canonical_alias", content: ##"{"alias":"\##(Self.general.rawValue)","alt_aliases":["#lobby:fabric.test"]}"##)
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [aliases]])
        let room = open.rooms[0]
        await open.openRoom(room)

        // Act
        let composer = try await Self.type("#lob", in: open)
        let offered = composer.suggestions.map(\.title)
        let sent = await Self.acceptAndSend(composer, in: open, room: room)
        await open.close()

        // Assert
        #expect(offered == [Self.general.rawValue])
        guard case .string(let html)? = sent?.content["formatted_body"], let link = MentionTarget.room(.alias(Self.general), via: []).matrixToURL else {
            Issue.record("the room link has no formatted body")
            return
        }
        #expect(html.contains(#"href="\#(link)""#))
    }
}
