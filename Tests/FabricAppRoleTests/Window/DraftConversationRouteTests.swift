import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// Choosing a person the account has no chat with, by every route a person can be chosen, opens the conversation as a
/// draft and sends nothing (DESIGN 3.17.1: nothing another person can see happens because someone looked at, searched
/// for or selected something). Each route ends in New Message with the person in "To:" and a composer with a note
/// explaining the first send. The server receives no `createRoom` and no invitation, and no creation is
/// recorded. The first message then creates the chat: the server receives one `createRoom` inviting the person, marked
/// direct, and the message is queued in the new room.
///
/// The checks before the send read the wire once the app is at rest after the route, so a route that creates or
/// invites fails at once rather than after the scene's patience. Alice shares the scene's room with the account but no
/// direct chat. Breakage (recorded 2026-11-13): with
/// `openDirectMessage(with:in:)` recording `sync.openDM` for a person with no chat, as it did before, every route but
/// New Message records the creation (and the server receives `createRoom`) at once, and the checks before the send fail.
@MainActor
@Suite(.scratchDirectory)
struct DraftConversationRouteTests {
    /// Choosing an existing recipient is reversible until the user commits.
    /// In particular Activity must never cover the newly addressed composer.
    @Test(arguments: ["activity", "threads", "drafts", "directory", "files"])
    func cancelReopensTheSurfaceThatAskedForANewMessage(_ source: String) async throws {
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let window = open.window
        await open.openRoom(open.rooms[0])
        switch source {
        case "activity": window.showActivityView()
        case "threads": window.presentThreadsPage()
        case "drafts": window.presentDraftsPage()
        case "directory": window.presentDirectory()
        default: window.chooseTab(.files)
        }
        let current = window.history.position
        let history = window.history.entries.count
        window.perform(.newMessage)
        let pane = try #require(window.newMessage?.pane)
        pane.field.add(PersonToken(user: DetailsActionsCompositionTests.carol, name: "Carol"))
        await open.scene.settle { window.newMessage?.originalDraft != nil }
        let composer = try #require(window.pane.composer)
        pane.onRequest?(.focusComposer)
        #expect(composer.model.room == DetailsActionsCompositionTests.direct)
        #expect(!composer.textView.isHiddenOrHasHiddenAncestor)
        #expect(window.window?.firstResponder === composer.textView)
        pane.onRequest?(.cancel)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(window.history.position == current && window.history.entries.count == history)
        switch source {
        case "activity": #expect(window.showsActivityFeedOnly)
        case "threads": #expect(window.threadsPage != nil)
        case "drafts": #expect(window.draftsPage != nil)
        case "directory": #expect(window.directoryPage != nil)
        default: await open.scene.settle { window.filesTab != nil }
        }
        await open.close()
    }

    @Test func newMessageTakesTheKeyboardInFrontOfResultsAndBackReturnsToThem() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let search = try #require(window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.isOpen && !search.page.cards.isEmpty }
        window.perform(.newMessage)
        let pane = try #require(window.newMessage?.pane)
        #expect(!search.isOpen && !pane.view.isHiddenOrHasHiddenAncestor)
        window.perform(.back)
        #expect(window.newMessage == nil)
        #expect(search.isOpen && search.page.model.text.text == "message")
        await open.close()
    }

    /// The routes to a person.
    enum Route: String, CaseIterable, Sendable {
        /// The search field's "Message <person>" row (the owner's route, 2026-11-13).
        case searchResult
        /// File › New Message with the person's Matrix ID typed into "To:".
        case newMessage
        /// The profile card a click on a sender opens, and its Message.
        case profileCard
        /// A mention pill of the person, whose card's Message.
        case mentionPill
        /// The person page a member list row opens in the conversation's details, and its Message.
        case memberList
        /// A link to the person (`matrix.to`, `matrix:u/`), whose person page's Message.
        case userLink
        /// A `matrix:` link to the person with `action=chat`.
        case chatLink
    }

    @Test(arguments: [Route.profileCard, .chatLink, .searchResult], [false, true])
    func messageOpensAnExistingConversationWithoutSendingTheSavedDraft(_ route: Route, immediately: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let window = open.window
        let shell = try #require(window.window as? ShellWindow)
        let direct = open.rooms[1]
        try await open.showRoomWithRows(direct)
        let saved = try #require(window.pane.composer)
        await open.scene.settle { saved.draftRestored }
        saved.textView.insertText("Check the proofs first.", replacementRange: saved.textView.selectedRange())
        try await open.showRoomWithRows(open.rooms[0])
        let room = try #require(window.pane.composer?.textView)
        try #require(shell.makeFirstResponder(room))
        if route == .searchResult {
            try #require(shell.shortcuts.perform("navigation.switcher"))
            let field = try #require(shell.firstResponder as? NSTextView)
            field.insertText(AppScene.alice.rawValue, replacementRange: field.selectedRange())
            await window.searchField.driver.settled()
            shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        } else {
            try await Self.choose(AppScene.alice, by: route, in: open)
        }
        if !immediately { await open.commandsSettled() }
        shell.sendEvent(try ComposerFocusRealWindowTests.key("h", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("i", shell))
        if immediately { shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36)) }
        await open.commandsSettled()
        #expect(open.session.shownRoom == direct)
        #expect(room.string.isEmpty)
        #expect(window.searchField.field.stringValue.isEmpty)
        #expect(window.pane.composer?.textView.string == "hi")
        #expect(window.pane.composerSurface.noticeRow.sentence.stringValue.contains("Check the proofs first."))
        await open.close()
    }

    @Test(arguments: [false, true])
    func aSecondJumpKeepsAnInterruptedFirstMessageOutOfBothConversations(fromNotice: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        let previous = try #require(controller.pane.composer?.textView)
        controller.openDirectMessage(with: AppScene.alice, in: open.session)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("h", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("i", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        let next = SearchConversation(room: open.rooms[2], name: "Room 2", mark: .privateRoom, line: .members(2), membership: .joined, encrypted: false)
        controller.searchField.onOpenConversation(next, "", false)
        await open.scene.settle { open.session.shownRoom == open.rooms[2] && open.session.interruptedFirstMessages.count == 1 }
        #expect(previous.string.isEmpty && controller.pane.composer?.textView.string.isEmpty == true)
        if fromNotice {
            let notice = try #require(controller.toasts.showing)
            let link = try #require(notice.subviews.compactMap { $0 as? ContentLinkButton }.first)
            link.performClick(nil)
            #expect(controller.toasts.showing == nil)
        } else {
            controller.perform(.newMessage)
            #expect(controller.toasts.showing == nil)
            let pane = try #require(controller.newMessage?.pane)
            pane.field.text = "Tess"
            pane.field.onTextChange?("Tess")
            #expect(pane.resumeButton.isHidden)
            pane.resumePressed()
            #expect(pane.field.text == "Tess" && open.session.interruptedFirstMessages.count == 1)
            pane.field.text = ""
            pane.field.onTextChange?("")
            pane.resumePressed()
        }
        #expect(controller.newMessage?.unaddressed?.composer.textView.string == "hi")
        #expect(controller.newMessage?.pane.people.isEmpty == true)
        await open.close()
    }

    @Test func typingBeforeTheFirstChatIsReadyOnlyWritesAnUnsentMessage() async throws {
        let open = try await Self.launch(messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let shell = try #require(open.window.window as? ShellWindow)
        let previous = try #require(open.window.pane.composer?.textView)
        try #require(shell.makeFirstResponder(previous))
        open.window.openDirectMessage(with: AppScene.alice, in: open.session)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("h", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("i", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        await open.commandsSettled()
        #expect(previous.string.isEmpty)
        #expect(open.window.newMessage?.pane.people == [AppScene.alice])
        #expect(open.window.pane.newConversationComposer?.textView.string == "hi")
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()
    }

    /// The route opens the draft and sends nothing; the first message creates the chat, invites Alice and is queued.
    @Test(arguments: Route.allCases)
    func choosingAPersonOpensADraftAndOnlyTheFirstMessageCreatesTheChat(_ route: Route) async throws {
        let open = try await Self.launch(messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let made = try RoomId("!made:fabric.test")

        try await Self.choose(AppScene.alice, by: route, in: open)
        _ = await open.scene.rest()
        await open.commandsSettled()
        let chosen = window.newMessage?.pane.people
        let line = window.pane.draftLine
        let createdBefore = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        let invitesBefore = open.scene.transport.requests(.post, under: "/_matrix/client/v3/rooms/").filter { Self.root(of: $0)?["user_id"] != nil }.count
        let intentsBefore = try await open.scene.intentKinds(of: open.account.key)
        var creations: [JSONView] = []
        var intentsAfter: [String] = []
        if let composer = window.pane.newConversationComposer, createdBefore == 0 {
            open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"\#(made.rawValue)"}"#)
            composer.textView.insertText("Hello Alice", replacementRange: NSRange(location: NSNotFound, length: 0))
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            await open.scene.settle { window.newMessage == nil && open.session.shownRoom == made }
            creations = open.scene.transport.requests(.post, "/_matrix/client/v3/createRoom").compactMap(Self.root(of:))
            intentsAfter = try await open.scene.intentKinds(of: open.account.key)
        }
        await open.close()

        #expect(chosen == [AppScene.alice])
        #expect(line == L10n.newMessageDraftLineOne())
        #expect(createdBefore == 0)
        #expect(invitesBefore == 0)
        #expect(!intentsBefore.contains("sync.openDM"))
        #expect(creations.count == 1)
        #expect((try? creations.first?.decode([String].self, at: "invite")) == [AppScene.alice.rawValue])
        #expect((try? creations.first?.decode(Bool.self, at: "is_direct")) == true)
        #expect(intentsAfter.contains("sync.sendRoomEvent"))
    }

    /// A slow creation can finish after the user has already gone back to another room.
    @Test func finishingAChatKeepsTheChosenRoomAndDeliversOnlyConfirmedWords() async throws {
        let open = try await Self.launch(messages: 1)
        let window = open.window
        let path = "/_matrix/client/v3/createRoom"
        let transport = open.scene.transport
        let made = try RoomId("!made:fabric.test")
        let proof = ComposerAttachment.file(URL(fileURLWithPath: "/proof.pdf"))
        transport.hold(.post, path)
        try await open.showRoomWithRows(open.rooms[0])
        window.showNewMessage(to: [AppScene.alice], in: open.session)
        await open.scene.settle { window.pane.newConversationComposer != nil }
        let first = try #require(window.pane.newConversationComposer)
        func type(_ words: String, into composer: ComposerController) {
            composer.textView.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        type("Hello Alice", into: first)
        first.send()
        await open.scene.settle { transport.count(.post, path) == 1 }
        #expect(window.pane.draftLine?.hasPrefix(L10n.timelineSending()) == true)
        #expect(window.pane.draftLine?.contains("Hello Alice") == true)
        type("Hello again", into: first)
        first.send()
        #expect(window.pane.draftLine?.contains("Hello again") == true)
        type("Work in progress", into: first)
        let remainder = first.textView.document
        first.attach([proof])
        window.closeNewMessage(restoring: true)
        try await open.showRoomWithRows(open.rooms[0])
        let current = try #require(window.pane.composer)
        type("In the original room", into: current)
        let focus = window.window?.firstResponder
        transport.answerOnce(.post, path, status: 200, body: #"{"room_id":"\#(made.rawValue)"}"#)
        await open.scene.settle { first.textView.string.isEmpty }
        _ = await open.scene.rest()
        await open.commandsSettled()
        let key = TimelineKey(account: open.account.key, room: made, thread: .main)
        let stored = try await window.draftKeeper?.drafts(of: open.account.key).first { $0.key == key }
        let kinds = try await open.scene.intentKinds(of: open.account.key)

        #expect(open.session.shownRoom == open.rooms[0])
        #expect(window.pane.composer === current)
        #expect(window.window?.firstResponder === focus)
        #expect(current.textView.string == "In the original room")
        #expect(current.attachments.isEmpty)
        #expect(transport.count(.post, path) == 1)
        #expect(kinds.filter { $0 == "sync.sendRoomEvent" }.count == 2)
        #expect(stored?.document == remainder)
        #expect(stored?.files?.items == [proof])
        await open.close()
    }

    /// Several people chosen in New Message: the draft names them, nothing is sent; the first message creates one group
    /// inviting both, not marked direct.
    @Test func severalPeopleOpenADraftAndOnlyTheFirstMessageCreatesTheGroup() async throws {
        let open = try await Self.launch(messages: 0)
        let window = open.window
        let carol = try UserId("@carol:fabric.test")
        let made = try RoomId("!group:fabric.test")

        window.showNewMessage(to: [AppScene.alice, carol], in: open.session)
        await open.scene.settle { window.newMessage?.pane.people == [AppScene.alice, carol] && window.pane.newConversationComposer != nil }
        await open.commandsSettled()
        let line = window.pane.draftLine
        SearchWindowTests.resize(try #require(window.window), to: NSSize(width: 482, height: 620))
        let notice = try #require(window.pane.body.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == line })
        #expect(window.pane.body.bounds.contains(notice.frame))
        #expect(notice.frame.height >= notice.intrinsicContentSize.height)
        let names = try #require(window.newMessage?.pane.field.tokens.map(\.name))
        let createdBefore = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        let composer = try #require(window.pane.newConversationComposer)
        open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"\#(made.rawValue)"}"#)
        composer.textView.insertText("Hello both", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await open.scene.settle { window.newMessage == nil && open.session.shownRoom == made }
        await open.scene.settle { window.timeline.displayed.contains { if case .outgoing = $0.content { true } else { false } } }
        let sent = window.timeline.displayed.compactMap { row -> String? in
            guard case .outgoing(let echo) = row.content else { return nil }
            return echo.body?.revealForDisplay()
        }
        let shown = window.header.content?.name
        let creations = open.scene.transport.requests(.post, "/_matrix/client/v3/createRoom").compactMap(Self.root(of:))
        await open.close()

        #expect(line == L10n.newMessageDraftLineGroup())
        #expect(shown == ListFormatter.localizedString(byJoining: names))
        #expect(sent == ["Hello both"])
        #expect(createdBefore == 0)
        #expect(creations.count == 1)
        #expect((try? creations.first?.decode([String].self, at: "invite")) == [AppScene.alice.rawValue, carol.rawValue])
        #expect((try? creations.first?.decode(Bool.self, at: "is_direct")) != true)
    }

    /// A fast second Return is an instruction to write, even when the local conversation lookup is behind.
    @Test func writingDuringRecipientLookupFollowsTheChosenPeople() async throws {
        let open = try await Self.launch(messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let original = try #require(window.pane.composer)
        original.textView.insertText("In the room", replacementRange: NSRange(location: NSNotFound, length: 0))
        let held = HeldFirstPass()
        window.newMessageLookup = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.perform(.newMessage)
        let draft = try #require(window.newMessage?.unaddressed?.composer)
        let editor = try #require(window.newMessage?.pane)
        draft.textView.insertText("First ", replacementRange: NSRange(location: NSNotFound, length: 0))
        draft.send()
        #expect(draft.textView.string == "First ")
        editor.field.add(PersonToken(user: AppScene.alice, name: "Alice"))
        await open.scene.settle { held.gate.waiting == 1 }
        editor.returnInEmptyField()
        #expect(window.window?.firstResponder === draft.textView)
        draft.textView.insertText("words", replacementRange: NSRange(location: NSNotFound, length: 0))
        held.gate.release()
        await open.scene.settle { window.pane.newConversationComposer != nil }
        let resolved = try #require(window.pane.newConversationComposer)
        #expect(window.window?.firstResponder === resolved.textView)
        #expect(resolved.textView.string == "First words")
        #expect(editor.field.text.isEmpty)
        #expect(original.textView.string == "In the room")
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()
    }

    /// The first person already has a DM. Adding a second must carry new work exactly
    /// once, without giving the second person a draft that predates this composition.
    @Test(arguments: [false, true])
    func addingSomeoneAfterWritingInAnExistingChat(previousDraft: Bool) async throws {
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let room = DetailsActionsCompositionTests.direct
        let carol = DetailsActionsCompositionTests.carol
        let window = open.window
        await open.openRoom(room)
        let original = try #require(window.pane.composer)
        await open.scene.settle { original.draftRestored }
        let prefix = previousDraft ? "Private notes. " : ""
        if previousDraft {
            original.textView.insertText(prefix, replacementRange: original.textView.selectedRange())
        }
        window.showNewMessage(to: [carol], in: open.session)
        await open.scene.settle { window.newMessage?.originalDraft != nil }
        let pane = try #require(window.newMessage?.pane)
        let message = try #require(window.pane.composer)
        message.textView.insertText("Review proofs", replacementRange: message.textView.selectedRange())
        let range = NSRange(location: prefix.utf16.count + 7, length: 6)
        message.textView.setSelectedRange(range)
        let photo = ComposerAttachment.image(Data([1, 2, 3]), typeIdentifier: "public.png")
        message.attach([photo])
        open.scene.prompts.holds = true
        let other = PersonToken(user: AppScene.alice, name: "Alice")
        pane.field.add(other)
        if previousDraft {
            let prompt = try #require(open.scene.prompts.held.last)
            prompt.answer(.cancelled)
            #expect(pane.people == [carol])
            #expect(message.textView.string == prefix + "Review proofs")
            #expect(message.attachments == [photo])
            pane.field.add(other)
            try #require(open.scene.prompts.held.last).answer(.confirmed)
        }
        await open.scene.settle { window.pane.newConversationComposer != nil }
        let group = try #require(window.pane.newConversationComposer)
        #expect(group.textView.string == prefix + "Review proofs")
        #expect(group.textView.selectedRange() == range)
        #expect(group.attachments == [photo])
        #expect(message.textView.string == prefix)
        #expect(message.attachments.isEmpty)
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()
    }

    @Test func anUntouchedPrivateDraftStaysInItsOwnChatWithItsSelectionAndFile() async throws {
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let window = open.window
        let room = DetailsActionsCompositionTests.direct
        await open.openRoom(room)
        let original = try #require(window.pane.composer)
        await open.scene.settle { original.draftRestored }
        let note = "Private note."
        let selection = NSRange(location: 8, length: 4)
        let file = ComposerAttachment.file(URL(fileURLWithPath: "/proof.pdf"))
        original.textView.insertText(note, replacementRange: original.textView.selectedRange())
        original.textView.setSelectedRange(selection)
        original.attach([file])
        await open.openRoom(open.rooms[0])
        for _ in 0..<2 {
            window.showNewMessage(to: [DetailsActionsCompositionTests.carol], in: open.session)
            await open.scene.settle { window.newMessage?.originalDraft != nil }
            let direct = try #require(window.pane.composer)
            #expect(direct.textView.string == note)
            #expect(direct.textView.selectedRange() == selection)
            #expect(direct.attachments == [file])
            let pane = try #require(window.newMessage?.pane)
            pane.field.add(PersonToken(user: AppScene.alice, name: "Alice"))
            await open.scene.settle { window.pane.newConversationComposer != nil }
            let group = try #require(window.pane.newConversationComposer)
            #expect(group.textView.string.isEmpty)
            #expect(group.attachments.isEmpty)
            window.closeNewMessage(restoring: true)
            await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        }
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()
    }

    @Test func aRoomOutsideTheDMsPageCanReceiveAnUnsentNewMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let room = open.rooms[1]
        let window = open.window
        await open.scene.settled { window.chooseRailTab(.directMessages) }
        await open.scene.settle { open.session.listModel.filter == .people && !open.session.list.displayed.contains { $0.id == room } }
        window.perform(.newMessage)
        let editor = try #require(window.newMessage?.pane)
        let scratch = try #require(window.newMessage?.unaddressed?.composer)
        scratch.textView.insertText("Still a draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.field.text = "#Room 1"
        editor.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor.field.input))
        await open.scene.settle { !editor.picker.loadingRooms }
        #expect(editor.picker.panel.rows.first?.accessibilityLabel()?.contains("Room 1") == true)
        _ = editor.field.control(editor.field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        await open.scene.settle { window.newMessage == nil }
        await open.scene.settle { open.session.list.displayed.contains { $0.id == room } }
        #expect(open.session.listView.tab == .home && open.session.list.selectedRoom == room)
        #expect(open.session.shownRoom == room)
        #expect(window.pane.composer?.textView.string == "Still a draft")
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/user_directory/search") == 0)
        #expect(try await open.session.surface.echoes.echoes(in: room).isEmpty)
        await open.close()
    }

    @Test func aFirstMessageReaddressedToTheOpenRoomNeverSilentlyCombinesWithItsDraft() async throws {
        let open = try await Self.launch(messages: 1)
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let window = open.window
        let original = try #require(window.pane.composer)
        original.textView.insertText("Earlier", replacementRange: NSRange(location: NSNotFound, length: 0))
        open.scene.prompts.holds = true
        window.perform(.newMessage)
        let editor = try #require(window.newMessage?.pane)
        let scratch = try #require(window.newMessage?.unaddressed?.composer)
        scratch.textView.insertText("New note", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.onRequest?(.room(room))
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        #expect(original.textView.string == "Earlier")
        open.scene.prompts.held.last?.answer(.cancelled)
        #expect(window.newMessage?.unaddressed?.composer === scratch)
        #expect(scratch.textView.string == "New note" && original.textView.string == "Earlier")
        editor.onRequest?(.room(room))
        await open.scene.settle { open.scene.prompts.held.contains { $0.isOpen } }
        open.scene.prompts.held.last?.answer(.confirmed)
        #expect(window.newMessage == nil)
        #expect(original.textView.string == "Earlier\nNew note")
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()
    }

    /// The room underneath cannot rename the draft, and a changed recipient list covers its old editor until resolved.
    @Test func theEditorFollowsTheResolvedRecipientsWhileTheRoomRefreshes() async throws {
        let open = try await Self.launch(messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.showNewMessage(to: [AppScene.alice], in: open.session)
        await open.scene.settle { window.pane.newConversationComposer != nil }
        let editor = try #require(window.newMessage?.pane)
        let first = try #require(window.pane.newConversationComposer)
        let name = try #require(editor.field.tokens.first?.name)
        let held = HeldFirstPass()
        window.newMessageLookup = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let carol = try UserId("@carol:fabric.test")

        first.textView.insertText("Print proofs", replacementRange: NSRange(location: NSNotFound, length: 0))
        let selected = NSRange(location: 6, length: 6)
        first.textView.setSelectedRange(selected)
        window.refreshShell()
        let namesAfterRefresh = window.pane.composerSurface.subject.name
        editor.field.add(PersonToken(user: carol, name: "Carol"))
        await open.scene.settle { held.gate.waiting == 1 }
        let previousEditorHidden = first.textView.isHiddenOrHasHiddenAncestor
        editor.returnInEmptyField()
        let previousEditorFocused = window.window?.firstResponder === first.textView
        held.gate.release()
        await open.scene.settle { window.pane.newConversationComposer !== first && window.pane.newConversationComposer != nil }
        let namesAfterLookup = window.pane.composerSurface.subject.name
        let newEditorVisible = window.pane.newConversationComposer?.textView.isHiddenOrHasHiddenAncestor == false
        let group = try #require(window.pane.newConversationComposer)
        #expect(group.textView.string == "Print proofs")
        #expect(group.textView.selectedRange() == selected)
        editor.field.remove(at: 1)
        await open.scene.settle { window.pane.newConversationComposer !== group && window.pane.newConversationComposer != nil }
        #expect(window.pane.newConversationComposer?.textView.string == "Print proofs")
        editor.field.remove(at: 0)
        let unaddressed = try #require(window.newMessage?.unaddressed?.composer)
        #expect(unaddressed.textView.string == "Print proofs")
        #expect(unaddressed.textView.selectedRange() == selected)
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 0)
        await open.close()

        #expect(namesAfterRefresh == name)
        #expect(previousEditorHidden && !previousEditorFocused)
        #expect(namesAfterLookup == ListFormatter.localizedString(byJoining: [name, "Carol"]))
        #expect(newEditorVisible)
    }

    /// A shared room supplies a selectable match while the directory is still looking for other people.
    @Test func aLocalRecipientCanBeChosenBeforeTheDirectoryAnswers() async throws {
        let open = try await Self.launch(messages: 1)
        let path = "/_matrix/client/v3/user_directory/search"
        let transport = open.scene.transport
        transport.hold(.post, path)
        open.window.perform(.newMessage)
        let pane = try #require(open.window.newMessage?.pane)

        pane.field.text = "alice"
        pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        await open.scene.settle { transport.count(.post, path) == 1 }
        pane.view.layoutSubtreeIfNeeded()
        let current = pane.picker.panel.current?.user
        _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let chosen = pane.people
        transport.answerOnce(.post, path, status: 200, body: #"{"limited":false,"results":[{"user_id":"@alice:remote.test","display_name":"Alice"}]}"#)
        _ = await open.scene.rest()
        let after = pane.people
        await open.close()

        #expect(current == AppScene.alice)
        #expect(chosen == [AppScene.alice])
        #expect(after == chosen)
    }

    /// New Message's suggestions follow only the newest search: "To:" first reads Carol's user ID, whose profile lookup
    /// the server holds; the person then types Dave's instead, whose lookup answers at once and shows Dave; then Carol's
    /// answer arrives. Dave stays suggested, and Return adds Dave's chip, never Carol's.
    @Test func anOlderPeopleSearchAnsweringLastChangesNothingAndReturnAddsThePersonShown() async throws {
        let open = try await Self.launch(messages: 0)
        let window = open.window
        let carol = try UserId("@carol:remote.test")
        let dave = try UserId("@dave:remote.test")
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/user_directory/search", status: 200, body: #"{"limited":false,"results":[]}"#)
        transport.hold(.get, "/_matrix/client/v3/profile/\(carol.rawValue)")
        transport.answer(.get, "/_matrix/client/v3/profile/\(dave.rawValue)", status: 200, body: #"{"displayname":"Dave Newer"}"#)
        window.perform(.newMessage)
        let pane = try #require(window.newMessage?.pane)
        func type(_ text: String) {
            pane.field.text = text
            pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        }
        func suggested() -> PersonSuggestion? {
            pane.view.layoutSubtreeIfNeeded()
            return pane.picker.panel.isHidden ? nil : pane.picker.panel.current
        }
        type(carol.rawValue)
        await open.scene.settle { transport.count(.get, "/_matrix/client/v3/profile/\(carol.rawValue)") == 1 }
        type(dave.rawValue)
        await open.scene.settle { suggested()?.name == "Dave Newer" }

        transport.answerOnce(.get, "/_matrix/client/v3/profile/\(carol.rawValue)", status: 200, body: #"{"displayname":"Carol Older"}"#)
        _ = await open.scene.rest()
        let shown = suggested()
        _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        _ = await open.scene.rest()
        let chosen = pane.people
        await open.close()

        #expect(shown?.user == dave, "the suggestion shown is \(String(describing: shown))")
        #expect(chosen == [dave])
    }

    /// New Message shows only the newest lookup's conversation: "To:" first holds Alice, whose lookup is held as a slow
    /// store would hold it; the person replaces her with Carol, whose lookup lands at once; then Alice's lands. The pane
    /// keeps Carol's draft, and the first message, sent with Return, creates the conversation with Carol alone; without
    /// the order kept, the draft was Alice's and the message went to her.
    @Test func anOlderConversationLookupLandingLastIsDroppedAndTheSendGoesToThePersonShown() async throws {
        let open = try await Self.launch(messages: 0)
        let window = open.window
        let carol = try UserId("@carol:fabric.test")
        let made = try RoomId("!carol:fabric.test")
        let held = HeldFirstPass()
        window.newMessageLookup = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.showNewMessage(to: [AppScene.alice], in: open.session)
        await open.scene.settle { held.gate.waiting == 1 }
        let pane = try #require(window.newMessage?.pane)
        pane.field.remove(at: 0)
        pane.field.add(PersonToken(user: carol, name: "Carol"))
        await open.scene.settle { window.pane.newConversationComposer != nil }
        let lineBefore = window.pane.draftLine

        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let lineAfter = window.pane.draftLine
        let people = pane.people
        let composer = try #require(window.pane.newConversationComposer)
        open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"\#(made.rawValue)"}"#)
        composer.textView.insertText("Hello Carol", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await open.scene.settle { window.newMessage == nil && open.session.shownRoom == made }
        let creations = open.scene.transport.requests(.post, "/_matrix/client/v3/createRoom").compactMap(Self.root(of:))
        await open.close()

        #expect(people == [carol])
        #expect(lineAfter == lineBefore, "the draft line changed to \(String(describing: lineAfter))")
        #expect(creations.count == 1)
        #expect((try? creations.first?.decode([String].self, at: "invite")) == [carol.rawValue])
    }

    /// A window over one room shared with Alice (and `messages` messages from her), whose server facts offer room
    /// versions, owned by this process, its wire answering the read-back a creation makes before its request (no joined
    /// room carries the creation's key yet).
    private static func launch(messages: Int) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1, messages: messages) { scene, account in
            try await scene.recordFacts(versions: ["v1.12"], capabilities: RoomCreationCompositionTests.modern, of: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        return open
    }

    /// The JSON body of `request`, nil when it has none.
    private static func root(of request: SeenRequest) -> JSONView? {
        try? JSONDocument.parse(request.body).root
    }

    private static func choose(_ person: UserId, by route: Route, in open: OpenWindow) async throws {
        let window = open.window
        switch route {
        case .searchResult:
            window.searchField.onMessage(person)
        case .newMessage:
            window.perform(.newMessage)
            let pane = try #require(window.newMessage?.pane)
            pane.field.text = person.rawValue
            pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
            _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        case .profileCard:
            window.showProfileCard(of: person, in: open.session, at: CGPoint(x: 200, y: 300))
            await open.scene.settle { window.details.card != nil }
            window.details.card?.press(.message)
        case .mentionPill:
            window.pane.open(.mention(.user(person), action: nil), in: open.timelineKey)
            await open.scene.settle { window.details.card != nil || window.details.panel != nil }
            if let card = window.details.card {
                card.press(.message)
            } else {
                PersonPanelProbe.pressMessage(in: window)
            }
        case .memberList:
            window.perform(.toggleInspector)
            await open.scene.settle { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == person } == true }
            let sheet = try #require(window.details.sheet)
            sheet.handle(.member(person))
            let page = try #require(sheet.pages.last?.profile)
            page.buttons.first?.performClick(nil)
        case .userLink:
            window.navigate(to: .user(open.account.key, person))
            await open.scene.settle { window.inspector.content == .profile(person) }
            PersonPanelProbe.pressMessage(in: window)
        case .chatLink:
            window.navigate(to: .chat(open.account.key, person))
        }
    }
}
