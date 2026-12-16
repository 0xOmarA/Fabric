import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// Links that ask to join, and what a link's pill says (DESIGN 3.15.5; the hostile-input audit's A7), through the
/// production window: a `matrix:` link with `action=join` opens the preview and, once it answers, asks the question its
/// bar would answer, naming the room; nothing is sent unless the person confirms. A link into a room the account cannot
/// preview asks "Join …?" naming the room by its address or ID. A pill shows the person's or room's name as this Mac
/// knows it, or the identifier, never the sender's link text; `@room` is no link.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JoinLinkCompositionTests {
    /// The room the links name, on another server.
    static let room = "!elsewhere:a.example"
    /// Its summary paths.
    static let unstablePath = "/_matrix/client/unstable/im.nheko.summary/summary/!elsewhere:a.example"
    static let stablePath = "/_matrix/client/v1/room_summary/!elsewhere:a.example"
    /// Its join and knock paths.
    static let joinPath = "/_matrix/client/v3/join/!elsewhere:a.example"
    static let knockPath = "/_matrix/client/v3/knock/!elsewhere:a.example"

    /// A window whose server previews `room` with `joinRule`, named "Elsewhere" with the alias and four members.
    static func launch(joinRule: String) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.14"],"unstable_features":{"im.nheko.summary":true}}"#)
        let summary =
            ##"{"room_id":"!elsewhere:a.example","name":"Elsewhere","canonical_alias":"#elsewhere:a.example","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"\##(joinRule)","room_version":"10"}"##
        open.scene.transport.answer(.get, unstablePath, status: 200, body: summary)
        open.scene.transport.answer(.get, stablePath, status: 200, body: summary)
        open.scene.transport.answer(.post, joinPath, status: 200, body: #"{"room_id":"!elsewhere:a.example"}"#)
        open.scene.transport.answer(.post, knockPath, status: 200, body: #"{"room_id":"!elsewhere:a.example"}"#)
        return open
    }

    /// Opens `link` as a click in a message does, and waits until the link asked its question (which a confirmed answer
    /// follows by closing the preview at once) or the preview answered without one.
    static func open(_ link: String, in open: OpenWindow) async {
        let sheetsBefore = open.window.statistics.joinLinkSheets
        open.window.pane.navigate(DestinationParser.resolve(link, in: open.account.key))
        await open.scene.settle {
            if open.window.statistics.joinLinkSheets > sheetsBefore {
                return true
            }
            guard let model = open.window.roomPreviewPage?.model else {
                return false
            }
            if case .showing = model.state {
                return true
            }
            if case .failed = model.state {
                return true
            }
            return false
        }
        await open.commandsSettled()
    }

    /// The join link to `room`.
    static let joinLink = "matrix:roomid/elsewhere:a.example?via=b.example&action=join"
    /// The question before the room, on another server, is looked up (the owner's rule: nothing another server can see
    /// happens before the person agreed).
    static let lookUp = "This link points to a conversation on b.example that you are not in. Look it up?"

    /// A public room: the link asks 'Join "Elsewhere"?' with the room's address and count, and Cancel sends nothing and
    /// leaves the preview.
    @Test func aJoinLinkAsksOverThePreviewAndCancelJoinsNothing() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "public")
        open.scene.prompts.confirmation = .cancelled
        open.scene.prompts.answers[Self.lookUp] = .confirmed

        // Act
        await Self.open(Self.joinLink, in: open)
        let asked = open.scene.prompts.confirmations.dropFirst()
        let lookUp = open.scene.prompts.confirmations.first?.message
        let joins = open.scene.transport.count(.post, Self.joinPath)
        let stillPreviewing = open.window.roomPreviewPage != nil
        await open.close()

        // Assert
        #expect(lookUp == Self.lookUp)
        #expect(asked.map(\.message) == [L10n.joinLinkTitle(room: UserText("Elsewhere"))])
        #expect(asked.first?.detail.contains(L10n.joinLinkAddressAndCount(address: "#elsewhere:a.example", count: 4)) == true, "\(asked)")
        #expect(asked.first?.confirmTitle == L10n.joinLinkJoin())
        #expect(asked.first?.reach == .others)
        #expect(joins == 0)
        #expect(stillPreviewing)
    }

    /// Join in the question joins through the link's servers, once (the parameter is `via` from v1.12 and
    /// `server_name` before, `joining.yaml`, as the account's server facts say; either way the link's server is named).
    @Test func joinInTheQuestionJoinsThroughTheLinksServers() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "public")
        open.scene.prompts.confirmation = .confirmed

        // Act
        await Self.open(Self.joinLink, in: open)
        await open.scene.settle { open.scene.transport.count(.post, Self.joinPath) > 0 }
        let joins = open.scene.transport.requests(.post, Self.joinPath)
        await open.close()

        // Assert
        #expect(joins.map { $0.query.filter { $0.name == "via" || $0.name == "server_name" }.map(\.value) } == [["b.example"]])
    }

    /// A knock room: the link asks 'Ask to join "Elsewhere"?' with a message field; Ask to Join sends the knock with the
    /// message as its reason. No join is sent.
    @Test func aJoinLinkToAKnockRoomAsksToJoinWithAMessage() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "knock")
        open.scene.prompts.textAnswer = "I'm on the climbing team"

        // Act
        await Self.open(Self.joinLink, in: open)
        await open.scene.settle { open.scene.transport.count(.post, Self.knockPath) > 0 }
        let asked = open.scene.prompts.textQuestions
        let knocks = open.scene.transport.requests(.post, Self.knockPath)
        let reason: JSONValue? = if case .object(let body)? = knocks.first?.json { body["reason"] } else { nil }
        let joins = open.scene.transport.count(.post, Self.joinPath)
        await open.close()

        // Assert
        #expect(asked.map(\.message) == [L10n.knockLinkTitle(room: UserText("Elsewhere"))])
        #expect(asked.first?.detail.contains(L10n.knockLinkManagers()) == true)
        #expect(asked.first?.confirmTitle == L10n.joinLinkAskToJoin())
        #expect(asked.first?.reach == .others)
        #expect(knocks.count == 1)
        #expect(reason == .string("I'm on the climbing team"))
        #expect(joins == 0)
    }

    /// A room that needs an invitation: once looked up, the preview's bar says so and the link asks nothing more.
    @Test func aJoinLinkToAnInviteOnlyRoomAsksNothingButTheLookUp() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "invite")

        // Act
        await Self.open(Self.joinLink, in: open)
        let asked = open.scene.prompts.confirmations.map(\.message) + open.scene.prompts.textQuestions.map(\.message)
        let sheets = open.window.statistics.joinLinkSheets
        await open.close()

        // Assert
        #expect(asked == [Self.lookUp])
        #expect(sheets == 0)
    }

    /// A link without `action=join` opens the preview once looked up, and asks nothing more.
    @Test func aPlainRoomLinkOpensThePreviewAfterTheLookUpAlone() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "public")

        // Act
        await Self.open("matrix:roomid/elsewhere:a.example?via=b.example", in: open)
        let asked = open.scene.prompts.confirmations.map(\.message)
        await open.close()

        // Assert
        #expect(asked == [Self.lookUp])
    }

    /// A link's lookup the server could not answer (503) or refused (400) keeps the room's ID under the title and says
    /// which, about the lookup and never about the room's messages, with Try Again (C-299).
    @Test(arguments: [(503, "M_UNKNOWN"), (400, "M_UNKNOWN")])
    func aFailedLookUpNamesTheRoomAndWhatFailed(status: Int, errcode: String) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.14"],"unstable_features":{"im.nheko.summary":true}}"#)
        let failure = #"{"errcode":"\#(errcode)","error":"no"}"#
        open.scene.transport.answer(.get, Self.unstablePath, status: status, body: failure)
        open.scene.transport.answer(.get, Self.stablePath, status: status, body: failure)

        // Act
        await Self.open("matrix:roomid/elsewhere:a.example?via=b.example", in: open)
        let page = open.window.roomPreviewPage
        let lines = page?.shownLines ?? []
        let retries = page.map { FirstClickTests.views(of: FormButton.self, in: $0.view).filter { $0.title == FormsCopy.tryAgain }.count } ?? 0
        await open.close()

        // Assert
        let said = status == 503 ? L10n.roomPreviewLookupUnreachable() : L10n.roomPreviewLookupRefused()
        #expect(lines == [Self.room, said], "\(lines)")
        #expect(!lines.contains(L10n.roomPreviewMessagesUnavailable()))
        #expect(retries == 1)
    }

    /// A permalink to a message of a room the account is not in asks before joining, and the question names the room by
    /// its ID (which names its server), never by the text the link showed.
    @Test func theJoinQuestionOfAMessageLinkNamesTheRoom() async throws {
        // Arrange
        let open = try await Self.launch(joinRule: "public")
        open.scene.prompts.confirmation = .cancelled

        // Act
        open.window.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!elsewhere:a.example/$ev:a.example?via=b.example", in: open.account.key))
        await open.scene.settle { !open.scene.prompts.confirmations.isEmpty }
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(asked.map(\.message) == [L10n.joinLinkTitle(room: UserText("!elsewhere:a.example"))])
    }

    /// A message whose pills' link texts lie about what they name, and an `@room`.
    static let pills =
        #"{"msgtype":"m.text","body":"see","format":"org.matrix.custom.html","formatted_body":"see <a href='https://matrix.to/#/!x:evil.org'>#announcements</a> and <a href='https://matrix.to/#/@mallory:evil.org'>@Alice (IT)</a> and <a href='https://matrix.to/#/@alice:fabric.test'>whoever</a> @room"}"#

    /// Room links keep the sender's wording beside a pill that opens the actual destination. Person pills use their
    /// local name or identifier, and `@room` is drawn without a link.
    @Test func authoredRoomLinkWordsDoNotChangeThePillsDestination() async throws {
        // Arrange
        let roomId = try RoomId("!room0:fabric.test")
        let message = SceneMessage(room: roomId, id: "$pills:fabric.test", type: "m.room.message", content: Self.pills, timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [message])
        try await open.showRoomWithRows(roomId)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()

        // Act
        let texts = FirstClickTests.views(of: MessageTextView.self, in: open.window.timeline.table)
        let pills = texts.flatMap(\.regionFrames).compactMap { region -> MentionTarget? in
            if case .mention(let target, _) = region.target {
                return target
            }
            return nil
        }
        let shown = texts.compactMap { $0.text.map { $0.text(in: $0.fullRange) } }.joined(separator: "\n")
        await open.close()

        // Assert
        let linkedRoom = try RoomId("!x:evil.org")
        #expect(shown.contains("#announcements"), "\(shown)")
        #expect(pills.contains(.room(.id(linkedRoom), via: [])))
        #expect(!shown.contains("Alice (IT)"), "\(shown)")
        #expect(!shown.contains("whoever"), "\(shown)")
        #expect(shown.contains("@mallory:evil.org"), "\(shown)")
        #expect(shown.contains("@room"), "\(shown)")
        #expect(!pills.contains(.roomNotification))
    }
}
