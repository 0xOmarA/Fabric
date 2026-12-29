import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's Files tab in the production window (DESIGN.md 3.13.8, 3.26.1, 3.26.4): pressed through
/// Accessibility as VoiceOver and the acceptance driver press it, it replaces the message list with the room's photos
/// and videos, newest first, then its documents; the filter and the count follow; opening an item shows Quick Look over
/// the tab's items in their shown order. The tab is the one the window builds over the account's store.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabCompositionTests {
    /// Both accounts use the same room ID. Only the first has these two local files.
    @Test func aSwitchReopensOnlyTheOwnersFilesAndSearchField() async throws {
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, extra: [1, 2].map(FilesTabPointerTests.document)) { scene, _ in
            let other = try await scene.signInSecondAccount()
            try await scene.join([SceneRoom(room: room, name: "Same room")], in: other.key)
        }
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(room)
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: controller)
        await open.scene.settle { controller.filesTab?.shownEntries.count == 2 }
        let files = try #require(controller.filesTab)
        files.searchField.stringValue = "doc1"
        _ = files.searchField.sendAction(files.searchField.action, to: files.searchField.target)
        try #require(window.makeFirstResponder(files.searchField))
        files.searchField.currentEditor()?.selectedRange = NSRange(location: 3, length: 1)
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        try await open.showHeader(of: room)
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: controller)
        await open.scene.settle { controller.filesTab?.showsNothingYet == false }
        let other = try #require(controller.filesTab)
        #expect(other.model !== files.model && other.shownEntries.isEmpty)
        try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        let returned = try #require(controller.filesTab)
        #expect(returned.model === files.model)
        #expect(returned.searchField.stringValue == "doc1")
        #expect(returned.shownEntries.map(\.id.rawValue) == ["$doc1:fabric.test"], "Awaiting local files: \(returned.showsNothingYet)")
        #expect(returned.searchField.currentEditor()?.selectedRange == NSRange(location: 3, length: 1))
        await open.close()
    }

    @Test func backFromAnotherRoomContinuesEditingTheFileQuery() async throws {
        let open = try await OpenWindow.launch(rooms: 2, extra: (1...12).map(FilesTabPointerTests.document))
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { controller.shownFacts?.room == open.rooms[0] }
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: controller)
        await open.scene.settle { controller.filesTab?.shownEntries.count == 12 }
        let files = try #require(controller.filesTab)
        files.choose(.documents)
        files.searchField.stringValue = "doc1"
        _ = files.searchField.sendAction(files.searchField.action, to: files.searchField.target)
        let window = try #require(controller.window as? ShellWindow)
        try #require(window.makeFirstResponder(files.searchField))
        let lastDigit = NSRange(location: 3, length: 1)
        files.searchField.currentEditor()?.selectedRange = lastDigit
        open.session.openFromConversationList(open.rooms[1], origin: .pointer)
        await open.scene.settle { controller.shownFacts?.room == open.rooms[1] }
        controller.perform(.back)
        window.sendEvent(try ComposerFocusRealWindowTests.key("8", window, code: 28))
        await open.scene.settle { controller.filesTab?.showsNothingYet == false }
        let returned = try #require(controller.filesTab)
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        #expect(returned.searchField.stringValue == "doc8")
        #expect(returned.searchField.currentEditor()?.selectedRange == NSRange(location: 4, length: 0))
        #expect(controller.pane.composer?.textView.string == "")
        await open.close()
    }

    @Test func backFromAFileKeepsTheFilteredSelection() async throws {
        let docs = (1...32).map(FilesTabPointerTests.document)
        let open = try await OpenWindow.launch(rooms: 1, extra: docs + [Self.photo(42)])
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { controller.shownFacts?.room == open.rooms[0] }
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: controller)
        await open.scene.settle { controller.filesTab?.shownEntries.count == 33 }
        let files = try #require(controller.filesTab)
        files.choose(.documents)
        files.searchField.stringValue = "doc1"
        _ = files.searchField.sendAction(files.searchField.action, to: files.searchField.target)
        controller.window?.layoutIfNeeded()
        let index = IndexPath(item: 9, section: 0)
        let target = try #require(files.shownEntries.dropFirst(index.item).first)
        controller.window?.makeFirstResponder(files.grid)
        files.grid.selectionIndexPaths = [index]
        files.grid.scrollToItems(at: [index], scrollPosition: .bottom)
        controller.window?.layoutIfNeeded()
        let place = files.readingPlace()

        files.perform(.showInConversation, on: target)
        await open.scene.settle { controller.filesTab == nil && controller.history.current?.target == .message(target.id) }
        controller.perform(.back)
        await open.scene.settle { controller.filesTab?.showsNothingYet == false }
        let returned = try #require(controller.filesTab)
        controller.window?.layoutIfNeeded()
        returned.view.layoutSubtreeIfNeeded()
        _ = await open.scene.rest()
        #expect(returned.segment == .documents && returned.searchField.stringValue == "doc1")
        #expect(returned.grid.selectionIndexPaths == [index])
        #expect(returned.grid.focused)
        #expect(controller.window?.firstResponder === returned.grid)
        #expect(returned.windowFrame(of: target.id) != nil)
        #expect(returned.litItems == [target.id])
        #expect(returned.readingPlace() == place)
        await open.close()
    }

    /// A round trip to Messages keeps an unchanged file listing ready for the very next paint.
    @Test func returningToFilesDoesNotScanTheSameHistoryAgain() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.photo(1)])
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] }
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: open.window)
        await open.scene.settle { open.window.filesTab?.shownEntries.count == 1 }
        let tab = try #require(open.window.filesTab)
        await open.commandsSettled()
        let model = tab.model
        let before = model.statistics.readsStarted

        try PinsTabCompositionTests.press(L10n.headerTabMessages(), in: open.window)
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: open.window)
        let reopened = try #require(open.window.filesTab)
        let immediate = reopened.shownEntries.count
        _ = await open.scene.rest()
        let after = reopened.model.statistics.readsStarted
        await open.close()

        #expect(reopened.model === model)
        #expect(immediate == 1)
        #expect(before == after)
    }

    /// An edit can add a link to an otherwise uninteresting plain message. A link need not be literal
    /// in the original body. Code in the formatted version remains private to that version.
    @Test func galleryFindsEditsAndFormattedOrEscapedLinksWhileSkippingPlainRows() async throws {
        let room = try RoomId("!room0:fabric.test")
        let original = try EventId("$agenda:fabric.test")
        let agenda = SceneMessage.ownText(original.rawValue, in: room, body: "Agenda", at: 1_700_000_420_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.media + [agenda] + Self.linkExamples)
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.window.shownFacts?.room == room }
        let button = try #require(open.window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = button.accessibilityPerformPress()
        await open.scene.settle { open.window.filesTab?.model.content.links.count == 2 }
        let tab = try #require(open.window.filesTab)
        let before = tab.model.content.links.map(\.url.rawValue)
        let edit = EditLifetimeCompositionTests.editResponse(of: original, in: room, body: "https://example.org/agenda")
        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: edit)
        await open.scene.settle { tab.model.content.links.count == 3 }
        let after = tab.model.content.links
        let files = tab.shownEntries.count
        await open.close()

        #expect(before == ["https://example.org/team", "https://example.org/notes"])
        #expect(after.map(\.url.rawValue) == before + ["https://example.org/agenda"])
        #expect(after.last?.event == original)
        #expect(files == 4)
    }

    /// A link that appears in the room's transcript also appears in All and in the Links filter.
    @Test func filesTabListsSharedLinksInAllAndLinks() async throws {
        let room = try RoomId("!room0:fabric.test")
        let url = "https://example.org/releases/fabric"
        let message = SceneMessage.text("$release-link:fabric.test", in: room, body: "Release notes are at \(url).", at: 1_700_000_150_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.media + [message])
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.window.shownFacts?.room == room }
        let button = try #require(open.window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = button.accessibilityPerformPress()
        await open.scene.settle { open.window.filesTab?.model.content.links.count == 1 }
        let tab = try #require(open.window.filesTab)
        let all = tab.model.content.links.map(\.url.rawValue)
        let fileCount = tab.shownEntries.count
        let reads = tab.model.statistics.readsStarted
        tab.choose(.links)
        let immediate = tab.model.content.entries.isEmpty && tab.model.content.links.count == 1
        await open.scene.settle { tab.model.content.entries.isEmpty && tab.model.content.links.count == 1 }
        let filtered = tab.model.content.links.map(\.url.rawValue)
        tab.choose(.documents)
        let documents = tab.shownEntries.count
        tab.choose(FilesTabSegment.photosAndVideos)
        let media = tab.shownEntries.count
        tab.choose(FilesTabSegment.all)
        let restored = tab.shownEntries.count
        let filteredReads = tab.model.statistics.readsStarted
        await open.close()

        #expect(all == [url] && filtered == [url])
        #expect(fileCount == 4)
        #expect(immediate && documents == 1 && media == 3 && restored == 4)
        #expect(filteredReads == reads)
    }

    /// Changed assignments reach the Files tab and each segment or media filter in its own window.
    @Test func liveAssignmentsOpenTheFilesTabAndApplyItsFilters() async throws {
        let bindings = ShortcutBindings()
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.media) { scene, _ in
            scene.parts.shortcutBindings = bindings
        }
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = try #require(open.window.window)
        await open.scene.settle { open.window.shownFacts?.room == room }
        let commands = try ["files.openTab", "files.photosOnly", "files.videosOnly", "files.allMedia", "files.documents", "files.photosAndVideos"].map { id in
            try #require(ShortcutRegistry.commands.first { $0.id == id })
        }
        let key = MenuKeyEquivalent("j", [.command, .control, .option])
        let event = try #require(MenuReachabilityTests.keyDown(key, in: window))
        let expectedCounts = [4, 2, 1, 3, 1, 3]
        var outcomes: [(id: String, assigned: Bool, taken: Bool, cleared: Bool, reset: Bool, count: Int)] = []

        for (command, count) in zip(commands, expectedCounts) {
            let assigned = bindings.set([key], for: command) == .available
            let taken = window.performKeyEquivalent(with: event)
            if assigned && taken { await open.scene.settle { open.window.filesTab?.shownEntries.count == count } }
            let visible = open.window.filesTab?.shownEntries.count ?? 0
            bindings.set([], for: command)
            let cleared = !window.performKeyEquivalent(with: event)
            bindings.set(command.defaultKeys, for: command)
            let reset = !window.performKeyEquivalent(with: event) && !bindings.hasOverride(for: command)
            outcomes.append((command.id, assigned, taken, cleared, reset, visible))
        }
        await open.close()

        #expect(outcomes.map(\.count) == expectedCounts)
        for outcome in outcomes {
            #expect(outcome.assigned, "\(outcome.id)")
            #expect(outcome.taken && outcome.cleared && outcome.reset, "\(outcome.id)")
        }
    }

    @Test func searchingForPhotosAndPagingThroughTheMatchesKeepTheSameSelection() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.photo(1), Self.photo(2), Self.photo(11)])
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] }
        try PinsTabCompositionTests.press(L10n.headerTabFiles(), in: open.window)
        let tab = try #require(open.window.filesTab)
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { tab.shownEntries.count == 3 }
        let window = try #require(open.window.window)
        try #require(window.makeFirstResponder(tab.searchField))
        let field = try #require(tab.searchField.currentEditor() as? NSTextView)
        field.insertText("pic1", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(tab.shownEntries.map(\.id.rawValue) == ["$pic11:fabric.test", "$pic1:fabric.test"])
        field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(window.firstResponder === tab.grid)
        tab.grid.keyDown(with: try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        let viewer = try #require(MediaViewer.showing(in: window))
        #expect(viewer.sequence.items.map(\.id) == tab.shownEntries.map(\.id))
        viewer.perform(.next)
        _ = await open.scene.rest()
        #expect(viewer.sequence.current.id.rawValue == "$pic1:fabric.test")
        #expect(viewer.sequence.items.map(\.id) == tab.shownEntries.map(\.id))
        viewer.close()
        #expect(tab.grid.selectionIndexPaths == [IndexPath(item: 1, section: 0)])
        #expect(tab.searchField.stringValue == "pic1")
        tab.grid.keyDown(with: try ComposerFocusRealWindowTests.key("\u{1B}", window, code: 53))
        #expect(tab.searchField.currentEditor() === window.firstResponder)
        let editor = try #require(tab.searchField.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(window.firstResponder === tab.grid)
        window.sendEvent(try ComposerFocusRealWindowTests.key("2", window, code: 19))
        #expect(tab.searchField.stringValue == "2")
        #expect(tab.shownEntries.map(\.id.rawValue) == ["$pic2:fabric.test"])
        let search = try #require(tab.searchField.currentEditor() as? NSTextView)
        search.insertText(" alice", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(tab.shownEntries.map(\.id.rawValue) == ["$pic2:fabric.test"])
        await open.close()
    }

    /// The room holds two photos, a video and a PDF. Files opens on All, the photos and the video newest first and then
    /// the PDF, in the card in place of the transcript and the composer; Media shows the photos and the video, Photos
    /// narrows it to the two photos; Files shows the PDF alone; opening the second photo of Photos shows it in the media viewer
    /// in the grid's order and with the Photos filter still in effect, and never Quick Look; opening the PDF
    /// hands Quick Look the documents.
    @Test func filesTabListsPhotosVideosAndDocumentsAndOpensThem() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.media)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 4 }
        let tab = try #require(window.filesTab)
        let all = tab.shownEntries.map(\.id.rawValue)
        tab.choose(FilesTabSegment.photosAndVideos)
        #expect(tab.shownEntries.allSatisfy { $0.kind == .image || $0.kind == .video })
        await open.scene.settle { window.filesTab?.shownEntries.count == 3 }
        let media = tab.shownEntries.map(\.id.rawValue)
        let inCard = tab.view.isDescendant(of: window.conversationCard.view) && !tab.view.isHiddenOrHasHiddenAncestor
        let transcriptHidden = window.timeline.view.isHiddenOrHasHiddenAncestor && window.pane.composerSurface.isHiddenOrHasHiddenAncestor
        tab.choose(FilesTabVisualFilter.photos)
        await open.scene.settle { window.filesTab?.shownEntries.count == 2 }
        let photos = tab.shownEntries.map(\.id.rawValue)
        tab.openItem(at: 1)
        let viewer = MediaViewer.showing(in: window.window)
        _ = await open.scene.rest()
        let pictures = (viewer?.sequence.current.id.rawValue, viewer?.sequence.items.map(\.id.rawValue), open.session.viewing.quickLookShown.isEmpty)
        viewer?.close()
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { window.filesTab?.shownEntries.count == 1 }
        let documents = tab.shownEntries.map(\.id.rawValue)
        tab.openItem(at: 0)
        await open.scene.settle { !open.session.viewing.quickLookShown.isEmpty }
        let series = open.session.viewing.quickLookShown.first?.series
        await open.close()

        #expect(all == ["$clip:fabric.test", "$dune:fabric.test", "$beach:fabric.test", "$report:fabric.test"])
        #expect(media == ["$clip:fabric.test", "$dune:fabric.test", "$beach:fabric.test"])
        #expect(inCard)
        #expect(transcriptHidden)
        #expect(photos == ["$dune:fabric.test", "$beach:fabric.test"])
        #expect(pictures.0 == "$beach:fabric.test")
        #expect(pictures.1 == photos)
        #expect(pictures.2)
        #expect(series?.entries.map(\.id.rawValue) == ["$report:fabric.test"])
        #expect(series?.index == 0)
        #expect(documents == ["$report:fabric.test"])
    }

    /// An empty segment keeps the keyboard in Files and gives it back to Media when the user switches back.
    @Test func switchingBetweenMediaAndEmptyFilesKeepsFocusLocal() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [FilesTabShareTests.pictureWithoutExtension()])
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 1)
        let window = try #require(open.window.window)
        let focused = window.makeFirstResponder(tab.grid)
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { (tab.stateView as? TextStateView)?.titleLabel?.stringValue == L10n.filesTabNoDocuments() }
        let stayed = window.firstResponder === tab.view
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { tab.shownEntries.count == 1 }
        let returned = window.firstResponder === tab.grid
        await open.close()
        #expect(focused)
        #expect(stayed)
        #expect(returned)
    }

    /// A room with no media shows All's empty state ("No Files") once its history is read, and each pill's own.
    @Test func filesTabOfARoomWithoutMediaShowsItsEmptyStates() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { (window.filesTab?.stateView as? TextStateView) != nil }
        let tab = try #require(window.filesTab)
        let allTitle = (tab.stateView as? TextStateView)?.titleLabel?.stringValue
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { (window.filesTab?.stateView as? TextStateView)?.titleLabel?.stringValue == L10n.filesTabNoPhotosOrVideos() }
        let photosTitle = (tab.stateView as? TextStateView)?.titleLabel?.stringValue
        tab.choose(FilesTabSegment.documents)
        await open.scene.settle { (window.filesTab?.stateView as? TextStateView)?.titleLabel?.stringValue == L10n.filesTabNoDocuments() }
        let documentsTitle = (tab.stateView as? TextStateView)?.titleLabel?.stringValue
        await open.close()

        #expect(allTitle == L10n.filesTabNoFiles())
        #expect(photosTitle == L10n.filesTabNoPhotosOrVideos())
        #expect(documentsTitle == L10n.filesTabNoDocuments())
    }

    /// A room whose only file is a document opens Files on All with that document, never on an empty view (C-404); the
    /// person's own choice of pill is kept afterwards.
    @Test func filesTabOfARoomWithOnlyADocumentShowsItOnAll() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.media.filter { $0.id == "$report:fabric.test" })
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab?.shownEntries.count == 1 }
        let tab = try #require(window.filesTab)
        await tab.model.settled()
        let opened = (tab.segment, tab.pills.map(\.isChosen), tab.shownEntries.map(\.id.rawValue), tab.stateView == nil)
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { (window.filesTab?.stateView as? TextStateView) != nil }
        await tab.model.settled()
        let chosen = (tab.segment, (tab.stateView as? TextStateView)?.titleLabel?.stringValue)
        await open.close()

        #expect(opened.0 == .all && opened.1 == [true, false, false, false] && opened.2 == ["$report:fabric.test"] && opened.3)
        #expect(chosen.0 == .photosAndVideos && chosen.1 == L10n.filesTabNoPhotosOrVideos())
    }

    /// Opening the Files tab of a room of 40 photos asks the media repository only for the tiles the grid has on screen,
    /// never for all 40, and sends no read receipt: the tab reads, it does not tell anyone.
    @Test func filesTabAsksOnlyForTheTilesOnScreenAndSendsNoReceipt() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: (0..<40).map(Self.photo))
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        await open.commandsSettled()
        let receiptsBefore = Self.receipts(in: open)
        let filesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabFiles() })

        _ = filesTab.accessibilityPerformPress()
        await open.scene.settle { window.filesTab != nil }
        let tab = try #require(window.filesTab)
        tab.choose(FilesTabSegment.photosAndVideos)
        await open.scene.settle { tab.shownEntries.count == 40 }
        tab.view.layoutSubtreeIfNeeded()
        await open.scene.settle { tab.subscribingItems == tab.grid.visibleItems().count }
        await open.commandsSettled()
        let onScreen = tab.grid.visibleItems().count
        let subscribing = tab.subscribingItems
        let asked = Set(open.scene.transport.paths.compactMap { path in
            path.range(of: #"fabric\.test/pic[0-9]+"#, options: .regularExpression).map { String(path[$0]) }
        })
        let receiptsAfter = Self.receipts(in: open)
        await open.close()

        #expect(onScreen > 0)
        #expect(onScreen < 40)
        #expect(subscribing == onScreen)
        #expect(asked.count <= onScreen)
        #expect(receiptsAfter == receiptsBefore)
    }

    /// The photo `pic<index>.png`, sent `100 + index` seconds after the scene's base time.
    static func photo(_ index: Int) -> SceneMessage {
        message(
            "$pic\(index):fabric.test",
            #"{"msgtype":"m.image","body":"pic\#(index).png","url":"mxc://fabric.test/pic\#(index)","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#,
            at: Int64(100 + index))
    }

    /// The receipts and read markers the scene's server received so far.
    static func receipts(in open: OpenWindow) -> Int {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") }.count
    }

    /// Link examples in the forms the room can receive, including JSON escapes and HTML-only destinations.
    private static let linkExamples: [SceneMessage] = [
        Self.message("$notes:fabric.test", #"{"msgtype":"m.text","body":"Notes","format":"org.matrix.custom.html","formatted_body":"<a href='https://example.org/notes'>Notes</a>"}"#, at: 430),
        Self.message("$plain:fabric.test", #"{"msgtype":"m.text","body":"https\u003a//example\u002eorg/team"}"#, at: 440),
        Self.message("$code:fabric.test", #"{"msgtype":"m.text","body":"https://example.org/code","format":"org.matrix.custom.html","formatted_body":"<code>https://example.org/code</code>"}"#, at: 450),
    ]

    /// The room's media: photos at 100 and 200, a PDF at 300, a video at 400 (seconds after the scene's base).
    static let media: [SceneMessage] = [
        message("$beach:fabric.test", #"{"msgtype":"m.image","body":"beach.png","url":"mxc://fabric.test/beach","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#, at: 100),
        message("$dune:fabric.test", #"{"msgtype":"m.image","body":"dune.png","url":"mxc://fabric.test/dune","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#, at: 200),
        message("$report:fabric.test", #"{"msgtype":"m.file","body":"report.pdf","url":"mxc://fabric.test/report","info":{"mimetype":"application/pdf","size":4321}}"#, at: 300),
        message("$clip:fabric.test", #"{"msgtype":"m.video","body":"clip.mp4","url":"mxc://fabric.test/clip","info":{"mimetype":"video/mp4","w":640,"h":480,"size":9999}}"#, at: 400),
    ]

    /// A message of the first room with `content`, sent `seconds` after the scene's base time.
    static func message(_ id: String, _ content: String, at seconds: Int64) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: id, type: "m.room.message", content: content, timestamp: 1_700_000_000_000 + seconds * 1_000)
    }
}
