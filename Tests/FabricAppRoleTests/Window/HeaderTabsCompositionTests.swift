import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's tabs in the production window (DESIGN.md 3.7.3, C35, C54's Threads list): the header's
/// Threads tab, pressed through Accessibility as VoiceOver and the acceptance driver press it, and View › Threads, found
/// in the window's own menu bar and sent along the responder chain, both replace the message list with the room's
/// threads; Messages brings the transcript back with its rows and the composer's draft; another conversation shows its
/// Messages tab; a row of the list opens the thread card beside it. Nothing is built by hand: the list is the one the
/// window builds over the account's store and its server thread list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeaderTabsCompositionTests {
    @Test(arguments: [HeaderTab.threads, .pins, .files])
    func aTabChoiceStopsEditingTheCoveredRoomImmediately(tab: HeaderTab) async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        window.keyboardNavigation = { false }
        let main = try #require(controller.pane.composer)
        await open.scene.settle { main.draftRestored && controller.shownFacts?.room == open.rooms[0] }
        try #require(window.makeFirstResponder(main.textView))
        main.textView.insertText("Room note", replacementRange: main.textView.selectedRange())
        let index = try #require(HeaderTab.allCases.firstIndex(of: tab))
        controller.header.tabs[index].performClick(nil)
        window.sendEvent(try ComposerFocusRealWindowTests.key("q", window, code: 12))
        _ = await open.scene.rest()
        let draft = main.textView.string
        let query = controller.filesTab?.searchField.stringValue
        await open.close()
        #expect(draft == "Room note")
        if tab == .files { #expect(query == "q") }
    }

    /// Looking for a file while answering someone must leave the reply intact.
    @Test func theChosenTabTakesTypingFromAnOpenThread() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let reply = try #require(controller.threadCard.composer)
        window.keyboardNavigation = { false }
        try #require(window.makeFirstResponder(reply.textView))
        reply.textView.insertText("I’ll find that badge.", replacementRange: reply.textView.selectedRange())
        let files = try #require(HeaderTab.allCases.firstIndex(of: .files))
        controller.header.tabs[files].performClick(nil)
        await open.scene.settle { controller.filesTab?.view.isHiddenOrHasHiddenAncestor == false }
        let query = try #require(controller.filesTab?.searchField)
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor === query.currentEditor())
        editor.insertText("studio", replacementRange: editor.selectedRange())
        #expect(query.stringValue == "studio")
        #expect(reply.textView.string == "I’ll find that badge.")
        let messages = try #require(HeaderTab.allCases.firstIndex(of: .messages))
        controller.header.tabs[messages].performClick(nil)
        #expect(controller.threadCard.composer === reply)
        #expect(window.firstResponder === controller.pane.composer?.textView)
        await open.close()
    }

    /// Switching away from the focused composer keeps Search closed through delayed tab loading.
    @Test(arguments: [HeaderTab.threads, .pins, .files], [false, true])
    func aTabReplacesTheFocusedComposerWithoutOpeningSearch(tab: HeaderTab, keyboardNavigation: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch()
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let controller = open.window
        await open.scene.settle { controller.shownFacts?.room == room }
        let window = try #require(controller.window as? ShellWindow)
        let composer = try #require(controller.pane.composer)
        let index = try #require(HeaderTab.allCases.firstIndex(of: tab))
        let button = controller.header.tabs[index]
        window.keyboardNavigation = { keyboardNavigation }
        window.layoutIfNeeded()
        composer.textView.string = "half a thought"
        try #require(window.makeFirstResponder(composer.textView))
        var toolbarTookFocus = false
        let field = controller.toolbar.searchField
        let record: @MainActor @Sendable (NSResponder?) -> Void = { responder in
            toolbarTookFocus = toolbarTookFocus || responder === field || (responder as? NSTextView)?.delegate === field
        }
        let observation = window.observe(\.firstResponder, options: .new) { _, change in
            MainActor.assumeIsolated { record(change.newValue ?? nil) }
        }

        button.performClick(nil)
        await open.scene.settle { controller.pane.composerSurface.isHidden }
        let content = try #require(controller.pane.tabContent)
        let responder = window.firstResponder as? NSView
        let focused = keyboardNavigation ? responder === button : responder?.isDescendant(of: content.view) == true
        let searchOpened = toolbarTookFocus || controller.searchField.focused
        let selected = controller.shownTab
        let composerHidden = controller.pane.composerSurface.isHidden
        let draft = composer.textView.string
        observation.invalidate()
        await open.close()

        #expect(selected == tab)
        #expect(composerHidden)
        #expect(focused)
        #expect(!searchOpened)
        #expect(draft == "half a thought")
    }

    /// The accessibility element and its position in the main window's tree.
    private static func threads(in window: NSWindow) -> SuiteDriverCommands.Node? {
        guard let root = AccessibilityElement(window) else {
            return nil
        }
        var tab: SuiteDriverCommands.Node?
        SuiteDriverCommands.walk([root], depth: 12) { node in
            if node.element.role == "AXRadioButton", node.element.labels.contains(L10n.headerTabThreads()) {
                tab = node
            }
            return tab == nil
        }
        return tab
    }

    /// The first frame's Threads control keeps its identity and tree position as the room facts and first message arrive.
    @Test func threadsTabStaysAtItsFirstAccessibilityPath() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        await open.commandsSettled()
        open.session.showNoRoom()
        _ = await open.scene.rest()
        let window = open.window
        let shell = try #require(window.window)
        let room = open.rooms[0]
        let splitChildren = {
            AccessibilityElement(shell)?.children.first { $0.role == "AXSplitGroup" }?.children.map { "\($0.role) \($0.label)" } ?? []
        }

        open.session.open(room, origin: .keyboard)
        shell.layoutIfNeeded()
        shell.contentView?.layoutSubtreeIfNeeded()
        shell.contentView?.displayIfNeeded()
        let first = Self.threads(in: shell)
        let firstChildren = splitChildren()
        let firstFacts = window.shownFacts?.room
        await open.scene.settle { window.shownFacts?.room == room }
        _ = await open.scene.rest()
        shell.layoutIfNeeded()
        let withFacts = Self.threads(in: shell)
        open.scene.transport.answerOnce(
            .get, RoomLinksCompositionTests.syncPath, status: 200, body: LinkLandingCompositionTests.arrivals(in: room, count: 1))
        await open.scene.settle { !window.timeline.displayed.isEmpty }
        _ = await open.scene.rest()
        shell.layoutIfNeeded()
        let settled = Self.threads(in: shell)
        let lastChildren = splitChildren()
        let pressed = settled?.path == first?.path && (settled?.element.perform("AXPress") ?? false)
        if pressed {
            await open.scene.settle { window.threadsTab != nil }
        }
        let selected = window.shownTab
        await open.close()

        #expect(firstFacts == nil)
        let initial = try #require(first)
        let loaded = try #require(withFacts)
        let final = try #require(settled)
        #expect(initial.element.object === loaded.element.object)
        #expect(initial.path == loaded.path)
        #expect(initial.element.object === final.element.object)
        #expect(initial.path == final.path, "Split view children changed from \(firstChildren) to \(lastChildren)")
        #expect(pressed && selected == .threads)
    }

    /// Pressing the header's Threads tab through Accessibility shows the room's threads in the conversation card in place
    /// of the transcript and the composer, the right card staying closed; the covered transcript reports no row to the
    /// attention publisher. Pressing Messages brings back the same transcript, its rows and the draft typed before.
    @Test func threadsTabReplacesTheMessagesAndMessagesBringsThemBack() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let composer = try #require(window.pane.composer)
        composer.textView.string = "half a thought"
        let rowsBefore = window.timeline.displayed.map(\.id)
        let threadsTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabThreads() })
        let messagesTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabMessages() })

        _ = threadsTab.accessibilityPerformPress()
        await open.scene.settle { window.threadsTab?.displayed.contains { $0.id == ThreadCardCompositionTests.root } == true }
        let list = window.threadsTab
        let listInCard = list.map { $0.view.isDescendant(of: window.conversationCard.view) && !$0.view.isHiddenOrHasHiddenAncestor } ?? false
        let transcriptHidden = window.timeline.view.isHiddenOrHasHiddenAncestor
        let composerHidden = window.pane.composerSurface.isHiddenOrHasHiddenAncestor
        let rightCard = window.split.isRightCardShown
        await open.scene.settle { Self.conversationTimeline(of: window) == TimelineView.none }
        let reportedUnderThreads = Self.conversationTimeline(of: window)
        _ = messagesTab.accessibilityPerformPress()
        await open.scene.settle { window.pane.tabContent == nil }
        let transcriptBack = !window.timeline.view.isHiddenOrHasHiddenAncestor && !window.pane.composerSurface.isHiddenOrHasHiddenAncestor
        let rowsAfter = window.timeline.displayed.map(\.id)
        let draft = window.pane.composer?.textView.string
        let tabAfter = window.shownTab
        await open.close()

        #expect(listInCard)
        #expect(list?.model?.room == open.rooms[0])
        #expect(transcriptHidden)
        #expect(composerHidden)
        #expect(!rightCard)
        #expect(reportedUnderThreads == TimelineView.none)
        #expect(transcriptBack)
        #expect(rowsAfter == rowsBefore)
        #expect(draft == "half a thought")
        #expect(tabAfter == .messages)
    }

    /// View › Threads is in the window's View menu, enabled with a joined room shown, reaches the window's menu router
    /// from the transcript, and chooses the header's Threads tab: the header selects it and the list shows.
    @Test func viewThreadsMenuItemChoosesTheThreadsTab() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let nswindow = try #require(window.window)
        nswindow.makeFirstResponder(window.timeline.table)
        let sweep = MenuSweep(window: window)
        let entry = sweep.entries(from: nswindow.firstResponder).first { $0.path == "\(L10n.menuView()) › \(L10n.menuThreads())" }

        var sent = false
        if let entry, let action = entry.item.action {
            sent = NSApplication.shared.sendAction(action, to: entry.target, from: entry.item)
            await open.scene.settle { window.threadsTab?.displayed.contains { $0.id == ThreadCardCompositionTests.root } == true }
        }
        let selected = window.header.selectedTab
        await open.close()

        #expect(entry?.hidden == false)
        #expect(entry?.enabled == true)
        #expect(sent)
        #expect(selected == .threads)
    }

    /// With the Threads tab of the first room chosen, opening the second room shows its Messages tab: the list goes with
    /// the room it listed, and the header selects Messages.
    @Test func anotherConversationShowsItsMessagesTab() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        await open.scene.settle { window.threadsTab != nil }
        let listed = window.threadsTab != nil

        await open.openRoom(open.rooms[1])
        await open.scene.settle { window.shownFacts?.room == open.rooms[1] }
        let tab = window.shownTab
        let content = window.pane.tabContent
        let transcriptShown = !window.timeline.view.isHiddenOrHasHiddenAncestor
        await open.close()

        #expect(listed)
        #expect(tab == .messages)
        #expect(content == nil)
        #expect(transcriptShown)
    }

    /// Choosing a row of the Threads tab opens its thread in the thread card beside the list, which stays in the
    /// conversation card (Slack's channel threads with a thread open).
    @Test func threadsTabRowOpensTheThreadCardBesideTheList() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        await open.scene.settle { window.threadsTab?.displayed.contains { $0.id == ThreadCardCompositionTests.root } == true }
        let list = window.threadsTab
        let index = list?.displayed.firstIndex { $0.id == ThreadCardCompositionTests.root }

        if let list, let index {
            await open.scene.settled { list.openThread(list.displayed[index].id) }
            await open.scene.settle { window.threadCard.timeline.displayed.count >= 2 }
        }
        let opened = ThreadCardCompositionTests.cardIsOpen(open)
        let listStays = list != nil && window.threadsTab === list && window.shownTab == .threads
        await open.close()

        #expect(index != nil)
        #expect(opened)
        #expect(listStays)
    }

    /// The window's header offers the four tabs whose content the window shows: Messages, Threads, Pins and Files, each
    /// visible and in the header's Accessibility tab group, in that order; no tab button is hidden, so none is pressed
    /// without showing.
    @Test func headerOffersOnlyTheTabsTheWindowServes() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.header.layoutSubtreeIfNeeded()

        let drawn = window.header.tabs.filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.accessibilityLabel() ?? "" }
        let group = window.header.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }
            .first { $0.accessibilityRole() == .tabGroup }
        let exposed = (group?.accessibilityChildren() ?? []).compactMap { ($0 as? any NSAccessibilityProtocol)?.accessibilityLabel() }
        for tab in window.header.tabs where tab.isHidden {
            _ = tab.accessibilityPerformPress()
        }
        let afterHiddenPresses = window.shownTab
        await open.close()

        #expect(drawn == [L10n.headerTabMessages(), L10n.headerTabThreads(), L10n.headerTabPins(), L10n.headerTabFiles()])
        #expect(exposed == [L10n.headerTabMessages(), L10n.headerTabThreads(), L10n.headerTabPins(), L10n.headerTabFiles()])
        #expect(afterHiddenPresses == .messages)
    }

    /// The conversation card's timeline in the window's attention facts.
    static func conversationTimeline(of window: MainWindowController) -> TimelineView? {
        guard case .app(let app) = window.publisher.facts else {
            return nil
        }
        return app.timeline
    }
}
