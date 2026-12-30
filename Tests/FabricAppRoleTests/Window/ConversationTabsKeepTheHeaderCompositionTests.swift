import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation's tabs are views under one header (the owner's report of 2026-11-24, "This is a tab. It should
/// function like a tab"; finding C-439): Threads, Pins and Files change only the area under the tab row. The header and
/// its tab row stay the same views at the same places and nothing else draws over them, the title row's pixels do not
/// change, choosing a tab opens nothing else, Messages comes back as it was left (scroll, draft, keyboard), the tab's
/// mark follows the click while content loads, and Back and Forward walk the tabs before leaving the conversation.
/// On develop 5f01d2e269 the three tabs' surfaces painted the card's colour over the header, which left an empty band
/// with no tabs and no way back, and Back left the conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationTabsKeepTheHeaderCompositionTests {
    /// The window around the conversation while the tabs are chosen.
    enum Layout: String, CaseIterable, Sendable, RawValueTestArgument {
        /// A room at 1200 x 800 pt.
        case room
        /// The smallest window, where the tab labels fold to their symbols.
        case smallest
        /// The thread panel open beside the conversation.
        case threadPanel
        /// A direct conversation with its details panel open beside it (a room's details open as a sheet, under which no
        /// tab can be chosen).
        case details
        /// A direct conversation.
        case direct
        /// A room in the dark appearance.
        case dark

        /// A window showing the first room in this layout.
        @MainActor
        func launch() async throws -> OpenWindow {
            let open = try await ThreadCardCompositionTests.launch(direct: self == .direct || self == .details, laterMessages: 30)
            let window = try #require(open.window.window)
            window.setContentSize(self == .smallest ? ShellWindow.minimumSize : NSSize(width: 1200, height: 800))
            if self == .dark {
                window.appearance = NSAppearance(named: .darkAqua)
            }
            if self == .threadPanel {
                try await ThreadCardCompositionTests.openFromRepliesBar(open)
            } else {
                try await open.showRoomWithRows(open.rooms[0])
            }
            if self == .details {
                await open.scene.settle { open.window.headerFacts != nil }
                open.window.perform(.toggleInspector)
                await open.commandsSettled()
                await open.scene.settle { open.window.split.isRightCardShown }
            }
            await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] && open.window.header.shows(.files) }
            window.contentView?.layoutSubtreeIfNeeded()
            return open
        }
    }

    /// What the header and the card show while one tab is chosen.
    struct Shown: Equatable, CustomStringConvertible {
        /// The tab the header selects.
        let tab: HeaderTab
        /// The tab drawn and read as chosen.
        let marked: HeaderTab?
        /// Whether the card's header slot holds the window's one header, shown.
        let sameHeaderShown: Bool
        let headerFrame: CGRect
        /// Each tab's leading edge in the header.
        let tabEdges: [CGFloat]
        /// Whether the tab's content (or the transcript) lies wholly under the tab row.
        let contentUnderTabRow: Bool
        /// Hiding the tab pane must leave every pixel of the shared header intact.
        let unobscured: Bool
        /// Whether everything under the tab row draws only inside its own area: a tab's surface that fills more than its
        /// bounds (since macOS 14 a view's drawing is not clipped to them) cannot reach the header above it.
        let underTabRowClips: Bool
        /// The title row, as the card draws it.
        let titleRow: Data
        /// Whether search took the keyboard, a sheet opened, or the details or thread panel changed.
        let openedSomething: Bool

        var description: String {
            "\(tab) marked \(String(describing: marked)), header \(sameHeaderShown) at \(headerFrame), tabs \(tabEdges), under \(contentUnderTabRow), "
                + "unobscured \(unobscured), clipped \(underTabRowClips), opened \(openedSomething)"
        }
    }

    /// The tabs of `header` that read as chosen.
    static func marked(in header: ConversationHeaderView) -> HeaderTab? {
        zip(header.tabs, HeaderTab.allCases).first { button, _ in (button.accessibilityValue() as? Bool) == true }?.1
    }

    /// Captures the rendered window including all siblings.
    static func pixels(of view: NSView, in rect: CGRect) throws -> Data {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: bitmap)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// What the window shows now, against the panel state `panels` it had before the tab was chosen.
    static func shown(_ controller: MainWindowController, panels: Bool) throws -> Shown {
        let window = try #require(controller.window)
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        root.needsDisplay = true
        window.display()
        let header = controller.header
        let frame = header.convert(header.bounds, to: root)
        let visible = try pixels(of: root, in: frame)
        let title = try pixels(of: root, in: CGRect(origin: frame.origin, size: CGSize(width: frame.width, height: ConversationHeaderView.titleRow)))
        // Keep the card backgrounds and header in place. Only the pane below the tabs changes opacity.
        let pane = controller.pane.view
        let opacity = pane.alphaValue
        defer { pane.alphaValue = opacity }
        pane.alphaValue = 0
        let uncovered = try pixels(of: root, in: frame)
        let content = controller.pane.tabContent.map { $0.view.isHiddenOrHasHiddenAncestor ? controller.timeline.view : $0.view } ?? controller.timeline.view
        let tabRowBottom = header.convert(header.bounds, to: nil).minY
        let contentTop = content.convert(content.bounds, to: nil).maxY
        let opened = controller.searchField.focused || window.attachedSheet != nil || controller.split.isRightCardShown != panels
        return Shown(
            tab: controller.shownTab, marked: marked(in: header),
            sameHeaderShown: controller.conversationCard.slots.controller(in: .header)?.view === header && !header.isHiddenOrHasHiddenAncestor,
            headerFrame: header.convert(header.bounds, to: nil), tabEdges: header.tabs.map(\.frame.minX),
            contentUnderTabRow: contentTop <= tabRowBottom + 0.5, unobscured: visible == uncovered, underTabRowClips: controller.pane.view.clipsToBounds,
            titleRow: title,
            openedSomething: opened)
    }

    /// Each tab, chosen with a click on it in each layout, keeps the header where it is with nothing drawn over it, the
    /// title row's pixels as they were and only the area under the tab row changed; it opens nothing else; the mark
    /// is on the chosen tab.
    @Test(arguments: Layout.allCases)
    func everyTabKeepsTheHeaderAndItsTabRow(_ layout: Layout) async throws {
        let open = try await layout.launch()
        let controller = open.window
        let panels = controller.split.isRightCardShown
        let before = try Self.shown(controller, panels: panels)

        var shown: [Shown] = []
        for tab in [HeaderTab.threads, .pins, .files, .messages] {
            let index = try #require(HeaderTab.allCases.firstIndex(of: tab))
            controller.header.tabs[index].performClick(nil)
            await open.scene.settle {
                Self.marked(in: controller.header) == tab && (tab == .messages || controller.pane.showsTabContent)
            }
            shown.append(try Self.shown(controller, panels: panels))
        }
        await open.close()

        #expect(before.unobscured && before.sameHeaderShown && before.underTabRowClips, "\(before)")
        for (tab, now) in zip([HeaderTab.threads, .pins, .files, .messages], shown) {
            #expect(now.tab == tab && now.marked == tab, "\(now)")
            #expect(now.sameHeaderShown, "\(now)")
            #expect(now.headerFrame == before.headerFrame, "\(now)")
            #expect(now.tabEdges == before.tabEdges, "\(now)")
            #expect(now.unobscured, "\(now)")
            #expect(now.titleRow == before.titleRow, "\(tab): the title row changed")
            #expect(now.contentUnderTabRow, "\(now)")
            #expect(!now.openedSomething, "\(now)")
        }
    }

    /// The tab selection follows the click, and Pins stays readable until Threads can show.
    @Test func aTabChosenAfterAnotherKeepsItsContentUntilTheNextIsReady() async throws {
        let open = try await Layout.room.launch()
        let controller = open.window
        let pins = try #require(HeaderTab.allCases.firstIndex(of: .pins))
        let threads = try #require(HeaderTab.allCases.firstIndex(of: .threads))
        let messages = Self.marked(in: controller.header)
        controller.header.tabs[pins].performClick(nil)
        let pinsMarked = Self.marked(in: controller.header)
        let messagesVisible = !controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.scene.settle { Self.marked(in: controller.header) == .pins && controller.pane.showsTabContent }
        let pinsView = try #require(controller.pane.tabContent?.view)

        controller.header.tabs[threads].performClick(nil)
        let marked = Self.marked(in: controller.header)
        let pinsVisible = controller.pane.children.contains { $0.view === pinsView } && !pinsView.isHiddenOrHasHiddenAncestor
        let transcriptHidden = controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.scene.settle { Self.marked(in: controller.header) == .threads && controller.pane.showsTabContent }
        let pinsGone = !controller.pane.children.contains { $0.view === pinsView }
        let transcriptHiddenAfter = controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.close()

        #expect(messages == .messages && pinsMarked == .pins && messagesVisible)
        #expect(marked == .threads)
        #expect(pinsVisible)
        #expect(transcriptHidden)
        #expect(pinsGone)
        #expect(transcriptHiddenAfter)
    }

    /// Messages after Threads shows the transcript as it was left: the same scroll offset, the same draft, and the
    /// keyboard in the message box.
    @Test func messagesComesBackAsItWasLeft() async throws {
        let open = try await Layout.room.launch()
        let controller = open.window
        let composer = try #require(controller.pane.composer)
        let clip = try #require(controller.timeline.table.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: max(clip.bounds.minY - 300, 0)))
        controller.timeline.table.enclosingScrollView?.reflectScrolledClipView(clip)
        composer.textView.string = "half a thought"
        try #require(controller.window?.makeFirstResponder(composer.textView) == true)
        await open.scene.settle { true }
        let offset = clip.bounds.origin

        let threads = try #require(HeaderTab.allCases.firstIndex(of: .threads))
        let messages = try #require(HeaderTab.allCases.firstIndex(of: .messages))
        controller.header.tabs[threads].performClick(nil)
        await open.scene.settle { controller.threadsTab != nil && Self.marked(in: controller.header) == .threads }
        controller.header.tabs[messages].performClick(nil)
        await open.scene.settle { controller.pane.tabContent == nil }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let offsetAfter = clip.bounds.origin
        let draft = composer.textView.string
        let keyboardInBox = controller.window?.firstResponder === composer.textView
        let transcriptShows = !controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.close()

        #expect(transcriptShows)
        #expect(offsetAfter == offset)
        #expect(draft == "half a thought")
        #expect(keyboardInBox)
    }

    @Test(arguments: [false, true])
    func openingTheCurrentConversationFromTheSidebarReturnsToMessages(press: Bool) async throws {
        let open = try await Layout.direct.launch()
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let list = open.session.list
        let composer = try #require(controller.pane.composer)
        let tab: HeaderTab = press ? .files : .threads
        let index = try #require(HeaderTab.allCases.firstIndex(of: tab))
        controller.header.tabs[index].performClick(nil)
        await open.scene.settle { controller.pane.showsTabContent }
        let selected = try #require(list.row(of: open.rooms[0]))
        try #require(selected == list.table.selectedRow)
        try #require(window.makeFirstResponder(list.table))
        if press {
            let row = try #require(list.table.rowView(atRow: selected, makeIfNecessary: true) as? RoomListRowView)
            #expect(row.pressTarget.accessibilityPerformPress())
            await open.commandsSettled()
        } else {
            window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        }
        window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        #expect(controller.shownTab == .messages)
        #expect(controller.pane.composer === composer && window.firstResponder === composer.textView)
        #expect(composer.textView.string == "y")
        controller.perform(.back)
        await open.commandsSettled()
        #expect(controller.shownTab == tab)
        await open.close()
    }

    /// Back after a tab shows Messages of the same conversation, Forward the tab again; Back from Messages leaves for
    /// the conversation the person came from; and Back into that conversation's tab, chosen there before, shows the tab.
    @Test func backAndForwardWalkTheTabsOfTheConversation() async throws {
        let open = try await ThreadCardCompositionTests.launch(laterMessages: 3)
        let controller = open.window
        let first = open.rooms[1]
        let second = open.rooms[0]
        await open.openRoom(first)
        await open.scene.settle { controller.shownFacts?.room == first && controller.header.shows(.pins) && !controller.paneCurtainShows }
        let pins = try #require(HeaderTab.allCases.firstIndex(of: .pins))
        let threads = try #require(HeaderTab.allCases.firstIndex(of: .threads))
        controller.header.tabs[pins].performClick(nil)
        await open.scene.settle { Self.marked(in: controller.header) == .pins }
        try await open.showRoomWithRows(second)
        await open.scene.settle { controller.shownFacts?.room == second && controller.header.shows(.threads) }
        controller.header.tabs[threads].performClick(nil)
        await open.scene.settle { controller.threadsTab != nil }
        var walked: [String] = []
        let note = {
            let shown = open.session.shownRoom
            walked.append("\(shown == first ? "first" : shown == second ? "second" : "other") \(controller.shownTab)")
        }
        note()

        for direction in [MenuCommand.back, .forward, .back, .back, .back] {
            controller.perform(direction)
            await open.scene.settle {
                guard let entry = controller.history.current else {
                    return false
                }
                return open.session.shownRoom == entry.room && controller.shownFacts?.room == entry.room && !controller.paneCurtainShows
                    && Self.marked(in: controller.header) == controller.shownTab
            }
            note()
        }
        await open.close()

        #expect(walked == ["second threads", "second messages", "second threads", "second messages", "first pins", "first messages"])
    }
}
