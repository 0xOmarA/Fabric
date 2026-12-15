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

    /// All dots in a completion come from the same snapshot, including an exact ID typed again as a member.
    @Test func aMentionMenuReadsPresenceOnceForItsOfferedRows() async throws {
        // Arrange
        let first = try UserId("@maker1:fabric.test")
        let second = try UserId("@maker2:fabric.test")
        let members = [first, second].map { SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: $0, stateKey: $0.rawValue) }
        let open = try await OpenWindow.launch(rooms: 1, state: [0: members])
        await open.waitUntilOwned()
        var batches: [[UserId]] = []
        let source = ComposerSuggestions(
            room: open.rooms[0], loading: open.session.surface.memberLoading,
            candidates: MentionCandidates(readers: open.session.surface.readers, own: open.account.userId),
            presence: { users in
                batches.append(users)
                return [first: .online, second: .away]
            })
        let prefix = try #require(AutocompleteTrigger.query(inLine: "@maker", lineStart: 0, position: .first))
        let exact = try #require(AutocompleteTrigger.query(inLine: second.rawValue, lineStart: 0, position: .first))

        // Act
        let matches = await source.suggestions(for: prefix, limit: 50)
        let single = await source.suggestions(for: exact, limit: 50)
        await open.close()

        // Assert
        #expect(batches == [[first, second], [second]])
        #expect(matches.map(\.presence) == [.online, .away])
        #expect(single.map(\.presence) == [.away])
    }

    /// "#lob" offers the room whose alternative alias is `#lobby`, by its name as the composer lists rooms; chosen and
    /// sent, the formatted body still links the canonical alias.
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
        #expect(offered == ["Room 1"])
        guard case .string(let html)? = sent?.content["formatted_body"], let link = MentionTarget.room(.alias(Self.general), via: []).matrixToURL else {
            Issue.record("the room link has no formatted body")
            return
        }
        #expect(html.contains(#"href="\#(link)""#))
    }
}
