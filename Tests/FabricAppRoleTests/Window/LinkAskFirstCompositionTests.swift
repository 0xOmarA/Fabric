import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A link asks before any server is asked about it (the owner's rule: nothing another party can see happens because
/// someone opened something; the link-path review of 2026-11-17): a conversation the account is in opens at once, by its
/// room ID or an address this Mac holds for it; any other is looked up only after "This link points to a conversation on
/// … Look it up?", and Cancel asks nobody. Links from another app (`ActivationQueue.open(urls:)`) follow the same rules,
/// say where they came from, collapse to the newest, show one sheet at a time, and a chat they ask for is a question
/// first. Every server a link names is made up on watcher.example; the account's own is fabric.test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkAskFirstCompositionTests {
    /// The question a link to a conversation on watcher.example asks.
    static let question = "This link points to a conversation on watcher.example that you are not in. Look it up?"

    /// The requests among `paths` that would make a server learn about a link: an address look-up, a room summary, a join
    /// or a knock, or anything naming watcher.example.
    static func asked(_ paths: ArraySlice<String>) -> [String] {
        paths.filter { path in
            let decoded = path.removingPercentEncoding ?? path
            return ["watcher.example", "/directory/", "summary", "/join/", "/knock/"].contains { decoded.contains($0) }
        }
    }

    /// The questions and notices still showing.
    static func showing(_ open: OpenWindow) -> [HeldPrompt] {
        open.scene.prompts.held.filter(\.isOpen)
    }

    /// Hands `urls` to the queue as macOS hands a `matrix:` link opened in another app.
    static func fromOutside(_ urls: [String], in open: OpenWindow) async {
        await open.composition.queue.open(urls: open.composition.takeSignInCallbacks(urls))
    }

    /// A link to a room by an ID that names no server (newer room versions' IDs have none) asks with the address it
    /// names and never says "another server" for a conversation that may well be on the account's own (C-96: the
    /// question named no room and called the account's server another).
    @Test func aLinkToARoomIDWithNoServerNamesItAndNoOtherServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.confirmation = .cancelled

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:roomid/unseen7", in: open.account.key))
        await open.scene.settle { open.window.statistics.linkLookUpsCancelled == 1 }
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        let words = asked.map { $0.message + " " + $0.detail }.joined(separator: " | ")
        #expect(asked.count == 1, "\(words)")
        #expect(!words.contains("another server"), "\(words)")
        #expect(words.contains("!unseen7"), "\(words)")
    }

    @Test func anUnknownAddressAsksFirstAndCancelAsksNobody() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.confirmation = .cancelled
        let before = open.scene.transport.paths.count

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:r/plans:watcher.example", in: open.account.key))
        await open.scene.settle { open.window.statistics.linkLookUpsCancelled == 1 }
        _ = await open.scene.rest()
        let paths = open.scene.transport.paths.dropFirst(before)
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(asked.map(\.message) == [Self.question])
        #expect(asked.first?.confirmTitle == "Look Up")
        #expect(asked.first?.defaultButton == .cancel)
        #expect(asked.first?.detail.contains("opened from outside") == false)
        #expect(Self.asked(paths).isEmpty)
    }

    @Test func lookUpAsksTheAddressesServerOnlyOnceAgreed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.holds = true
        let before = open.scene.transport.paths.count
        open.window.pane.navigate(DestinationParser.resolve("matrix:r/plans:watcher.example", in: open.account.key))
        await open.scene.settle { !Self.showing(open).isEmpty }
        _ = await open.scene.rest()
        let whileAsking = Self.asked(open.scene.transport.paths.dropFirst(before))
        let question = try #require(Self.showing(open).last)

        // Act
        question.answer(.confirmed)
        await open.scene.settle { !Self.asked(open.scene.transport.paths.dropFirst(before)).isEmpty }
        let afterAgreeing = Self.asked(open.scene.transport.paths.dropFirst(before))
        await open.close()

        // Assert
        #expect(question.message == Self.question)
        #expect(whileAsking.isEmpty)
        #expect(afterAgreeing.contains { ($0.removingPercentEncoding ?? $0).contains("/directory/room/#plans:watcher.example") })
    }

    @Test func anAddressThisMacHoldsForAJoinedConversationOpensWithoutAQuestion() async throws {
        // Arrange
        let published = try RoomId("!published:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: published, name: "Published", state: [Self.alias("#published:watcher.example")])], in: account.key)
        }
        let before = open.scene.transport.paths.count

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:r/published:watcher.example", in: open.account.key))
        await open.scene.settle { open.session.shownRoom == published }
        let paths = open.scene.transport.paths.dropFirst(before)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.isEmpty)
        #expect(Self.asked(paths).isEmpty)
    }

    @Test func aConversationOrMessageTheAccountHasOpensFromOutsideWithoutAQuestion() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let event = try EventId("$m1-0:fabric.test")

        // Act
        await Self.fromOutside(["matrix:roomid/room1:fabric.test?via=fabric.test"], in: open)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        await Self.fromOutside(["matrix:roomid/room1:fabric.test/e/m1-0:fabric.test?via=fabric.test"], in: open)
        await open.scene.settle { open.scene.milestones.milestones.contains(.eventShown(room: open.rooms[1], event: event)) }
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.isEmpty)
        #expect(open.scene.prompts.optionQuestions.isEmpty)
    }

    @Test func aBurstFromOutsideShowsOneQuestionAboutTheNewestAndAsksNoServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.holds = true
        let before = open.scene.transport.paths.count

        // Act
        await Self.fromOutside(["matrix:r/a1:watcher.example", "matrix:x/bad", "matrix:r/a2:watcher.example", "matrix:r/a3:watcher.example"], in: open)
        await Self.fromOutside(["matrix:r/a4:watcher.example"], in: open)
        await Self.fromOutside(["matrix:r/a5:watcher.example?action=join"], in: open)
        await open.scene.settle { !Self.showing(open).isEmpty }
        _ = await open.scene.rest()
        let showingAfterBurst = Self.showing(open).map(\.message)
        let asked = open.scene.prompts.confirmations.last
        await Self.fromOutside(["matrix:r/a6:watcher.example", "matrix:x/also-bad"], in: open)
        await open.scene.settle { open.window.statistics.refusedLinks == 1 }
        _ = await open.scene.rest()
        let showingAtEnd = Self.showing(open).map(\.message)
        let paths = open.scene.transport.paths.dropFirst(before)
        let dropped = open.composition.queue.statistics.droppedLinks
        await open.close()

        // Assert
        #expect(showingAfterBurst == [Self.question])
        #expect(asked?.detail.contains("This link was opened from outside Fabric: #a5:watcher.example") == true)
        #expect(asked?.detail.contains("It asks to join that conversation.") == true)
        #expect(showingAtEnd == [AppCopy.linkRefused(.unreadable)])
        #expect(Self.asked(paths).isEmpty)
        #expect(dropped == 4)
    }

    @Test func unreadableLinksFromOutsideSayOneNoticeWithTheirCount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.holds = true

        // Act
        await Self.fromOutside(["matrix:x/a", "matrix:x/b", "matrix:x/c"], in: open)
        await open.scene.settle { open.window.statistics.refusedLinks == 1 }
        await Self.fromOutside(["matrix:x/d"], in: open)
        await open.scene.settle { open.window.statistics.refusedLinks == 2 }
        let said = open.scene.prompts.informations
        let showing = Self.showing(open).map(\.message)
        await open.close()

        // Assert
        #expect(said == [AppCopy.linkRefused(.unreadableLinks(3)), AppCopy.linkRefused(.unreadable)])
        #expect(showing == [AppCopy.linkRefused(.unreadable)])
    }

    @Test func aChatLinkFromOutsideAsksBeforeNewMessageOpens() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let carol = try UserId("@carol:watcher.example")
        open.scene.prompts.confirmation = .cancelled
        await Self.fromOutside(["matrix:u/carol:watcher.example?action=chat"], in: open)
        await open.scene.settle { open.window.statistics.chatQuestions == 1 }
        _ = await open.scene.rest()
        let afterCancel = open.window.newMessage
        open.scene.prompts.confirmation = .confirmed

        // Act
        await Self.fromOutside(["matrix:u/carol:watcher.example?action=chat"], in: open)
        await open.scene.settle { open.window.newMessage?.pane.people == [carol] }
        let asked = open.scene.prompts.confirmations
        let people = open.window.newMessage?.pane.people
        await open.close()

        // Assert
        #expect(afterCancel == nil)
        #expect(asked.map(\.message) == ["Start a conversation with @carol:watcher.example?", "Start a conversation with @carol:watcher.example?"])
        #expect(asked.first?.defaultButton == .cancel)
        #expect(asked.first?.detail.contains("This link was opened from outside Fabric: @carol:watcher.example") == true)
        #expect(people == [carol])
    }

    @Test func aPersonLinkFromOutsideAsksUnlessThePersonIsKnown() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.prompts.confirmation = .cancelled
        let stranger = try UserId("@stranger:watcher.example")
        let before = open.scene.transport.paths.count

        // Act
        await Self.fromOutside(["matrix:u/stranger:watcher.example"], in: open)
        await open.scene.settle { open.window.statistics.personQuestions == 1 }
        _ = await open.scene.rest()
        let strangerShown = open.window.inspector.content == .profile(stranger)
        let paths = open.scene.transport.paths.dropFirst(before)
        await Self.fromOutside(["matrix:u/alice:fabric.test"], in: open)
        await open.scene.settle { open.window.inspector.content == .profile(AppScene.alice) }
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(asked.map(\.message) == ["This link points to a person on watcher.example you haven't met in Fabric. Look them up?"])
        #expect(asked.first?.defaultButton == .cancel)
        #expect(asked.first?.detail.contains("This link was opened from outside Fabric: @stranger:watcher.example") == true)
        #expect(!strangerShown)
        #expect(Self.asked(paths).isEmpty)
        #expect(paths.allSatisfy { !($0.removingPercentEncoding ?? $0).contains("stranger") }, "\(paths)")
    }

    /// The canonical-alias state of a room that publishes `alias`.
    static func alias(_ alias: String) -> SceneState {
        SceneState(type: "m.room.canonical_alias", content: "{\"alias\":\"\(alias)\"}")
    }
}
