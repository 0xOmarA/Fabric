import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// Result cards answer a click through the normal window and keep its history until a result is committed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchResultsPointerWindowTests {
    @Test func cancellingForwardContinuesAtTheSameResult() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let search = try #require(open.window.search)
        let page = search.page
        search.search(for: "message")
        await open.scene.settle { page.cards.count == 4 }
        let card = page.cards[1]
        let next = page.cards[2].result.record.event
        let share = try #require(card.accessibilityCustomActions()?.first { $0.name == L10n.messageMenuForward() })
        let recipient = ForwardRecipient(room: open.rooms[1], name: "Travel", face: .room(.open))
        page.forwarded = { [weak window] result in
            guard let window else { return }
            let subject = ForwardSubject(preview: MessagePreview(sender: "Ava", senderID: "", time: "", text: "Directions"),
                                         room: result.record.room, avatars: nil)
            ForwardMessageModal.show([recipient], subject: subject, in: window) { answer in
                #expect(answer == .cancelled)
            }
        }
        window.makeFirstResponder(nil)
        try #require(share.handler?() == true)
        let modal = try #require(ForwardMessageModal.showing(in: window))
        let picker = modal.card
        let editor = try #require(window.firstResponder as? NSTextView)
        _ = picker.control(picker.search, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(!modal.isShown && window.firstResponder === page.document)
        #expect(page.chosen == card.result.record.event && open.session.shownRoom == open.rooms[0])
        page.step(1)
        #expect(page.chosen == next)
        await open.close()
    }

    @Test func copyLinkFromSearchNeedsNoHoverAndKeepsTheConversation() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        open.window.pane.pasteboard = board
        let search = try #require(open.window.search)
        search.page.hover.pointerSource = { nil }
        search.search(for: "message")
        await open.scene.settle { search.page.cards.count == 4 }
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let copy = try #require(card.accessibilityCustomActions()?.first { $0.name == L10n.messageMenuCopyLink() })
        try #require(copy.handler?() == true)
        await open.scene.settle { board.string(forType: .string) != nil }
        let link = MentionTarget.fromLink(board.string(forType: .string) ?? "")
        #expect(link == .event(.id(open.rooms[1]), card.result.record.event, via: [try ServerName("fabric.test")]))
        #expect(search.isOpen && search.page.chosen == nil && open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test func embeddedFileOpensOnReleaseWithoutOpeningTheConversation() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
        let window = try #require(open.window.window)
        let search = try #require(open.window.search)
        let page = search.page
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        await open.scene.settled { search.search(for: "report") }
        await open.scene.settle { page.cards.first?.fileCards.isEmpty == false }
        let card = try #require(page.cards.first)
        let file = try #require(card.fileCards.first)
        var opened: [String] = []
        page.openedFile = { media, _ in opened.append(media.shownName) }
        window.layoutIfNeeded()
        let frame = file.convert(file.bounds, to: nil)
        let inside = CGPoint(x: frame.midX, y: frame.midY)
        let outside = CGPoint(x: frame.minX - 8, y: frame.midY)
        let hit = try #require(window.contentView?.hitTest(inside))
        #expect(hit === file)
        #expect(card.row.frame.height >= TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide)
        let down = try #require(Self.mouse(.leftMouseDown, at: inside, in: window))
        let up = try #require(Self.mouse(.leftMouseUp, at: inside, in: window))
        hit.mouseDown(with: down)
        hit.mouseDragged(with: try #require(Self.mouse(.leftMouseDragged, at: outside, in: window)))
        hit.mouseUp(with: up)
        hit.mouseDown(with: down)
        #expect(opened.isEmpty)
        hit.mouseUp(with: up)
        #expect(opened == ["report.pdf"])
        #expect(page.chosen == nil && search.isOpen)
        await open.close()
    }

    @Test func searchPicturesFollowTheMatchesAndKeepTheSearchOnClose() async throws {
        let photos = [1, 2].map(FilesTabCompositionTests.photo)
        let open = try await OpenWindow.launch(rooms: 1, extra: photos + FilesTabCompositionTests.media)
        let window = try #require(open.window.window)
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "pic") }
        await open.scene.settle { search.page.cards.count == 2 }
        let cards = search.page.cards
        let tile = try #require(cards.last?.fileCards.first)
        #expect(tile.accessibilityPerformPress())
        let viewer = try #require(MediaViewer.showing(in: window))
        #expect(viewer.sequence.items.map(\.id) == cards.map { $0.result.record.event })
        #expect(viewer.sequence.current.id == cards.last?.result.record.event)
        #expect(viewer.sequence.current.searchOrigin?.room == open.rooms[0])
        viewer.close()
        #expect(search.isOpen && search.page.chosen == cards.last?.result.record.event)
        #expect(window.firstResponder === search.page.document)
        await open.close()
    }

    /// A click selects the visible result it reaches and previews the event without visiting it.
    @Test func aClickSelectsAndPreviewsExactlyOneResult() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let first = try #require(open.rooms.first)
        let second = try #require(open.rooms.last)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(first, anchor: .liveEnd, thread: .main) }
        let history = controller.history.entries
        let search = try #require(controller.search)
        let page = search.page
        controller.perform(.search)
        SearchWindowTests.type("message", into: controller.searchField)
        await open.scene.settled { controller.searchField.driver.confirm() }
        await open.scene.settle { page.cards.count == 4 }
        let card = try #require(page.cards.last { $0.result.record.room == second })
        let target = card.result.record.event
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = card.convert(card.bounds, to: nil)
        let click = try #require(Self.mouse(.leftMouseDown, at: CGPoint(x: frame.midX, y: frame.midY), in: window))
        let release = try #require(Self.mouse(.leftMouseUp, at: CGPoint(x: frame.midX, y: frame.midY), in: window))
        let hit = window.contentView?.hitTest(click.locationInWindow)
        let receiver = try #require(hit as? SearchPageCardView, "\(String(describing: hit)) at \(frame)")

        await open.scene.settled {
            receiver.mouseDown(with: click)
            receiver.mouseUp(with: release)
        }
        await open.scene.settle { open.session.shownRoom == second }
        let chosen = page.cards.filter(\.chosen).map(\.result.record.event)
        let shown = open.session.shownRoom
        let visited = controller.history.entries
        let resultsOpen = search.isOpen
        let focused = window.firstResponder === page.document
        let enter = try ComposerFocusRealWindowTests.key("\r", window, code: 36)
        await open.scene.settled { window.sendEvent(enter) }
        let opened = !search.isOpen && open.session.shownRoom == second && controller.timeline.searchJump?.event == target
        await open.close()

        #expect(chosen == [target])
        #expect(shown == second)
        #expect(visited == history)
        #expect(resultsOpen)
        #expect(focused)
        #expect(opened)
    }

    /// A press on a card only shows its pressed face; the release inside chooses it, and a press dragged out of the card
    /// does nothing even when it comes back to be released (B-124, rule 6). Fails if the press opens the conversation
    /// before the release, or a press dragged out still chooses the card.
    @Test func aPressActsOnlyOnItsReleaseInsideTheCard() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let first = try #require(open.rooms.first)
        let second = try #require(open.rooms.last)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(first, anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        let page = search.page
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == 4 }
        let card = try #require(page.cards.first { $0.result.record.room == second })
        let frame = card.convert(card.bounds, to: nil)
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        let press = try #require(Self.mouse(.leftMouseDown, at: middle, in: window))
        let dragOut = try #require(Self.mouse(.leftMouseDragged, at: CGPoint(x: frame.midX, y: frame.maxY + 40), in: window))
        let dragBack = try #require(Self.mouse(.leftMouseDragged, at: middle, in: window))
        let release = try #require(Self.mouse(.leftMouseUp, at: middle, in: window))

        await open.scene.settled { card.mouseDown(with: press) }
        let shownWhileHeld = open.session.shownRoom
        let chosenWhileHeld = card.chosen
        await open.scene.settled {
            card.mouseDragged(with: dragOut)
            card.mouseDragged(with: dragBack)
            card.mouseUp(with: release)
        }
        let shownAfterDragOut = open.session.shownRoom
        let chosenAfterDragOut = card.chosen
        await open.scene.settled {
            card.mouseDown(with: press)
            card.mouseUp(with: release)
        }
        await open.scene.settle { open.session.shownRoom == second }
        let shownAfterRelease = open.session.shownRoom
        let chosenAfterRelease = card.chosen
        await open.close()

        #expect(shownWhileHeld == first)
        #expect(!chosenWhileHeld)
        #expect(shownAfterDragOut == first)
        #expect(!chosenAfterDragOut)
        #expect(shownAfterRelease == second)
        #expect(chosenAfterRelease)
    }

    /// The card under the pointer, and only that card, draws its hover; moving to another card moves it, and leaving the
    /// page drops it (B-125). Fails if no card follows the pointer, or two cards show the hover at once.
    @Test func theCardUnderThePointerAloneShowsTheHover() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        let page = search.page
        page.hover.pointerSource = { nil }
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == 4 }
        let cards = page.cards
        let middles = cards.map { card in
            let frame = card.convert(card.bounds, to: nil)
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        var pointer: CGPoint? = middles[0]
        page.hover.pointerSource = { pointer }
        let before = cards.flatMap(\.subviews).compactMap { $0 as? RowActionsBar }.count

        page.hover.recompute(.move)
        let overFirst = cards.map(\.hovered)
        #expect(cards[0].subviews.compactMap { $0 as? RowActionsBar }.isEmpty)
        // Crossing the message should not create its bar. Going directly
        // to the controls should reveal them before the next click.
        pointer = cards[0].convert(CGPoint(x: cards[0].bounds.maxX - 28, y: 20), to: nil)
        page.hover.recompute(.move)
        let firstBar = try #require(cards[0].subviews.compactMap { $0 as? RowActionsBar }.first)
        let firstButton = try #require(firstBar.buttons.first)
        let hit = firstButton.convert(CGPoint(x: firstButton.bounds.midX, y: firstButton.bounds.midY), to: page.document)
        let immediatelyHittable = cards[0].hitTest(hit)?.isDescendant(of: firstButton) == true
        pointer = middles[1]
        page.hover.recompute(.move)
        let overSecond = cards.map(\.hovered)
        let hidden = firstBar.isHidden
        let mounted = cards.flatMap(\.subviews).compactMap { $0 as? RowActionsBar }.count
        pointer = nil
        page.hover.recompute(.exit)
        let afterLeaving = cards.map(\.hovered)
        let card = cards[1]
        var resting = card.convert(CGPoint(x: 24, y: card.bounds.midY), to: nil)
        pointer = resting
        page.hover.recompute(.move)
        #expect(card.hovered)
        page.step(1)
        page.hover.recompute()
        page.hover.recompute(.move)
        #expect(page.cards.allSatisfy { !$0.hovered })
        resting.x += 4
        pointer = resting
        page.hover.recompute(.move)
        #expect(page.cards.contains { $0.hovered })
        await open.close()

        #expect(overFirst == [true, false, false, false])
        #expect(before == 0)
        #expect(immediatelyHittable)
        #expect(hidden)
        #expect(mounted == 1)
        #expect(overSecond == [false, true, false, false])
        #expect(afterLeaving == [false, false, false, false])
    }

    /// A left-button event at `point` (window coordinates) of `window`.
    static func mouse(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow, clickCount: Int = 1) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: clickCount, pressure: 1)
    }
}
