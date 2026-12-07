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
/// mark moves in the frame its content shows, and Back and Forward walk the tabs of the conversation before leaving it.
/// On develop 5f01d2e269 the three tabs' surfaces painted the card's colour over the header, which left an empty band
/// with no tabs and no way back, and Back left the conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationTabsKeepTheHeaderCompositionTests {
    /// The window around the conversation while the tabs are chosen.
    enum Layout: String, CaseIterable, Sendable, CustomTestStringConvertible {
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

        var testDescription: String { rawValue }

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
        /// The header's frame in the window.
        let headerFrame: CGRect
        /// Each tab's leading edge in the header.
        let tabEdges: [CGFloat]
        /// Whether the tab's content (or the transcript) lies wholly under the tab row.
        let contentUnderTabRow: Bool
        /// Picture points of the header area where the card draws something other than the header itself.
        let paintedOver: Int
        /// Whether everything under the tab row draws only inside its own area: a tab's surface that fills more than its
        /// bounds (since macOS 14 a view's drawing is not clipped to them) cannot reach the header above it.
        let underTabRowClips: Bool
        /// The title row, as the card draws it.
        let titleRow: [UInt32]
        /// Whether search took the keyboard, a sheet opened, or the details or thread panel changed.
        let openedSomething: Bool

        var description: String {
            "\(tab) marked \(String(describing: marked)), header \(sameHeaderShown) at \(headerFrame), tabs \(tabEdges), under \(contentUnderTabRow), "
                + "painted over \(paintedOver), clipped \(underTabRowClips), opened \(openedSomething)"
        }
    }

    /// The tabs of `header` that read as chosen.
    static func marked(in header: ConversationHeaderView) -> HeaderTab? {
        zip(header.tabs, HeaderTab.allCases).first { button, _ in (button.accessibilityValue() as? Bool) == true }?.1
    }

    /// The colours of `view`'s picture of `rect` (its own coordinates), one per 2 x 2 pt, as RGBA words.
    static func colours(of view: NSView, in rect: CGRect) -> [UInt32] {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else {
            return []
        }
        view.cacheDisplay(in: rect, to: rep)
        let scale = CGFloat(rep.pixelsWide) / max(rect.width, 1)
        let step = max(Int((2 * scale).rounded()), 1)
        return stride(from: 0, to: rep.pixelsHigh, by: step).flatMap { y in
            stride(from: 0, to: rep.pixelsWide, by: step).map { x in
                guard let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    return 0
                }
                let parts = [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent]
                return parts.reduce(UInt32(0)) { $0 << 8 | UInt32(($1 * 255).rounded()) }
            }
        }
    }

    /// What the window shows now, against the panel state `panels` it had before the tab was chosen.
    static func shown(_ controller: MainWindowController, panels: Bool) -> Shown {
        let window = controller.window
        window?.contentView?.layoutSubtreeIfNeeded()
        // A whole-window redraw, as a resize, the window coming forward or a change of appearance runs it on screen: every
        // view draws the rectangle it is asked to, and a view that paints past its own bounds shows it.
        window?.contentView?.needsDisplay = true
        window?.display()
        let header = controller.header
        let card = controller.conversationCard.view
        let headerInCard = header.frame
        let wholeCard = colours(of: card, in: card.bounds)
        let cardColumns = Int((card.bounds.width / 2).rounded(.up))
        let alone = colours(of: header, in: header.bounds)
        let headerColumns = Int((header.bounds.width / 2).rounded(.up))
        let headerRows = alone.count / max(headerColumns, 1)
        var paintedOver = 0
        for row in 0..<headerRows {
            for column in 0..<headerColumns {
                let cardRow = row + Int(headerInCard.minY / 2)
                let cardColumn = column + Int(headerInCard.minX / 2)
                let index = cardRow * cardColumns + cardColumn
                if wholeCard.indices.contains(index), wholeCard[index] != alone[row * headerColumns + column] {
                    paintedOver += 1
                }
            }
        }
        let titleRows = Int(ConversationHeaderView.titleRow / 2)
        let content = controller.pane.tabContent.map { $0.view.isHiddenOrHasHiddenAncestor ? controller.timeline.view : $0.view } ?? controller.timeline.view
        let tabRowBottom = header.convert(header.bounds, to: nil).minY
        let contentTop = content.convert(content.bounds, to: nil).maxY
        let opened = controller.searchField.focused || window?.attachedSheet != nil || controller.split.isRightCardShown != panels
        return Shown(
            tab: controller.shownTab, marked: marked(in: header),
            sameHeaderShown: controller.conversationCard.slots.controller(in: .header)?.view === header && !header.isHiddenOrHasHiddenAncestor,
            headerFrame: header.convert(header.bounds, to: nil), tabEdges: header.tabs.map(\.frame.minX),
            contentUnderTabRow: contentTop <= tabRowBottom + 0.5, paintedOver: paintedOver, underTabRowClips: controller.pane.view.clipsToBounds,
            titleRow: Array(alone.prefix(titleRows * headerColumns)),
            openedSomething: opened)
    }

    /// Each tab, chosen with a click on it in each layout, keeps the header where it is with nothing drawn over it, the
    /// title row's pixels as they were and only the area under the tab row changed; it opens nothing else; the mark
    /// is on the chosen tab.
    @Test(arguments: Layout.allCases)
    func everyTabKeepsTheHeaderAndItsTabRow(_ layout: Layout) async throws {
        // Arrange
        let open = try await layout.launch()
        let controller = open.window
        let panels = controller.split.isRightCardShown
        let before = Self.shown(controller, panels: panels)

        // Act
        var shown: [Shown] = []
        for tab in [HeaderTab.threads, .pins, .files, .messages] {
            let index = try #require(HeaderTab.allCases.firstIndex(of: tab))
            controller.header.tabs[index].performClick(nil)
            await open.scene.settle { Self.marked(in: controller.header) == tab }
            shown.append(Self.shown(controller, panels: panels))
        }
        await open.close()

        // Assert
        #expect(before.paintedOver == 0 && before.sameHeaderShown && before.underTabRowClips, "\(before)")
        for (tab, now) in zip([HeaderTab.threads, .pins, .files, .messages], shown) {
            #expect(now.tab == tab && now.marked == tab, "\(now)")
            #expect(now.sameHeaderShown, "\(now)")
            #expect(now.headerFrame == before.headerFrame, "\(now)")
            #expect(now.tabEdges == before.tabEdges, "\(now)")
            #expect(now.paintedOver == 0, "\(now)")
            #expect(now.titleRow == before.titleRow, "\(tab): the title row changed")
            #expect(now.contentUnderTabRow, "\(now)")
            #expect(!now.openedSomething, "\(now)")
        }
    }

    /// Mistake: Threads chosen after Pins taking Pins off at once and showing the transcript between the two tabs
    /// while Threads shows nothing yet, or leaving Pins behind once Threads shows.
    @Test func aTabChosenAfterAnotherKeepsTheOtherUpUntilItShows() async throws {
        // Arrange
        let open = try await Layout.room.launch()
        let controller = open.window
        let pins = try #require(HeaderTab.allCases.firstIndex(of: .pins))
        let threads = try #require(HeaderTab.allCases.firstIndex(of: .threads))
        controller.header.tabs[pins].performClick(nil)
        await open.scene.settle { Self.marked(in: controller.header) == .pins && controller.pane.showsTabContent }
        let pinsView = try #require(controller.pane.tabContent?.view)

        // Act
        controller.header.tabs[threads].performClick(nil)
        let waited = controller.threadsTab?.showsNothingYet == true
        let pinsStayed = controller.pane.children.contains { $0.view === pinsView } && !pinsView.isHiddenOrHasHiddenAncestor
        let transcriptHidden = controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.scene.settle { Self.marked(in: controller.header) == .threads && controller.pane.showsTabContent }
        let pinsGone = !controller.pane.children.contains { $0.view === pinsView }
        let transcriptHiddenAfter = controller.timeline.view.isHiddenOrHasHiddenAncestor
        await open.close()

        // Assert
        #expect(waited)
        #expect(pinsStayed)
        #expect(transcriptHidden)
        #expect(pinsGone)
        #expect(transcriptHiddenAfter)
    }

    /// Messages after Threads shows the transcript as it was left: the same scroll offset, the same draft, and the
    /// keyboard in the message box.
    @Test func messagesComesBackAsItWasLeft() async throws {
        // Arrange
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

        // Act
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

        // Assert
        #expect(transcriptShows)
        #expect(offsetAfter == offset)
        #expect(draft == "half a thought")
        #expect(keyboardInBox)
    }

    /// Back after a tab shows Messages of the same conversation, Forward the tab again; Back from Messages leaves for
    /// the conversation the person came from; and Back into that conversation's tab, chosen there before, shows the tab.
    @Test func backAndForwardWalkTheTabsOfTheConversation() async throws {
        // Arrange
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

        // Act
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

        // Assert
        #expect(walked == ["second threads", "second messages", "second threads", "second messages", "first pins", "first messages"])
    }

    /// The mark moves in the frame in which the chosen tab's content shows: Pins reads its pins first, and while it shows
    /// nothing yet the messages show under a Messages mark; no frame shows one tab's mark over another's content.
    @Test func theMarkAndTheContentChangeTogether() async throws {
        // Arrange
        let open = try await Layout.room.launch()
        let controller = open.window
        var frames: [String] = []
        let record = {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            let content: HeaderTab =
                controller.pinsTab.map { $0.view.isHiddenOrHasHiddenAncestor ? .messages : .pins } ?? .messages
            let now = "\(Self.marked(in: controller.header).map { "\($0)" } ?? "none") over \(content)"
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        let pins = try #require(HeaderTab.allCases.firstIndex(of: .pins))

        // Act
        controller.header.tabs[pins].performClick(nil)
        record()
        await open.scene.settle {
            record()
            return controller.pinsTab.map { !$0.view.isHiddenOrHasHiddenAncestor } ?? false
        }
        record()
        await open.close()

        // Assert
        #expect(frames == ["messages over messages", "pins over pins"], "\(frames)")
    }
}
