import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Landing on a message through a link (the owner's report of 2026-11-17), in the production window on the window's
/// manual clock: the message lands in view and flashes for one second, then the row shows nothing of it; a second
/// activation of the same link flashes again; a click on the row during the second neither ends the flash early nor
/// keeps it. Go › Back returns to the row the person was reading, at the same offset, also when the link was in the same
/// conversation; Go › Forward lands on the linked message again, with its flash. All IDs are made up on fabric.test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkLandingCompositionTests {
    /// The link to message 3 of conversation 0, far back in its 40 messages.
    static let farBack = "https://matrix.to/#/!room0:fabric.test/$m0-3:fabric.test"
    /// That message.
    static let target = try! EventId("$m0-3:fabric.test")
    /// A second link, to message 25 of the same conversation.
    static let second = "https://matrix.to/#/!room0:fabric.test/$m0-25:fabric.test"
    /// That message.
    static let secondTarget = try! EventId("$m0-25:fabric.test")

    /// Drives a warm link's scroll to completion on the scene's injected clock.
    private static func waitForLanding(_ event: EventId, in open: OpenWindow) async {
        let controller = open.window
        await open.scene.settle {
            controller.timeline.isAnimatingMessageLanding || row(of: event, in: controller)?.jumpFlash == .flashing
        }
        if controller.timeline.isAnimatingMessageLanding {
            await open.scene.time.advance(by: MotionToken.standard.duration)
            await open.scene.settle { row(of: event, in: controller)?.jumpFlash == .flashing }
        }
    }

    @Test func aLinkLandsAndFlashesForOneSecondThenShowsNothingAndFlashesAgainOnTheNextPress() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[1])

        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await Self.waitForLanding(Self.target, in: open)
        let view = try #require(Self.row(of: Self.target, in: controller))
        let landed = (open.session.shownRoom, view.jumpFlash, view.jumpTintColour != nil, view.showsJumpBar)
        let flash = try #require(controller.timeline.searchJump?.flash)
        let now = TimeSourceInstantClock(time.timeSource).now()
        await time.advance(by: now.duration(to: flash.upperBound) - .milliseconds(1))
        view.mouseDown(with: try Self.click(in: view, of: try #require(controller.window)))
        let almost = view.jumpFlash
        await time.advance(by: .milliseconds(1))
        await open.scene.settle { controller.timeline.searchJump?.phase == .ended }
        let gone = (view.jumpFlash, view.jumpTintColour, view.showsJumpBar)
        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await Self.waitForLanding(Self.target, in: open)
        let again = Self.row(of: Self.target, in: controller)?.jumpFlash
        await open.close()

        #expect(landed.0 == open.rooms[0])
        #expect(landed.1 == .flashing && landed.2 && landed.3)
        #expect(flash.lowerBound.duration(to: flash.upperBound) == .seconds(1))
        #expect(almost == .flashing, "a click during the second does not end the flash")
        #expect(gone.0 == .ended && gone.1 == nil && !gone.2, "after its second the row shows nothing of the flash")
        #expect(again == .flashing)
    }

    /// Escape from the recipient field reveals the mounted conversation immediately at its prior reading offset.
    @Test func escapingNewMessagePreservesTheMountedTranscriptAndReadingPosition() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 50)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        Self.scroll(controller, upBy: 400)
        let model = try #require(controller.timeline.model)
        let window = try #require(controller.window)
        window.makeFirstResponder(controller.timeline.table)
        let before = try #require(controller.timeline.readingPlace()?.anchors.first)

        controller.perform(.newMessage)
        let retained = controller.timeline.model === model
        let blankWhileEditing = controller.pane.view.isHidden
        let field = try #require(controller.newMessage?.pane.field)
        let handled = field.control(field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let after = controller.timeline.readingPlace()?.anchors.first
        let mayReadAgain = !controller.pane.view.isHidden && controller.timeline.model === model
        let returnedFocus = window.firstResponder === controller.timeline.table
        await open.close()

        #expect(retained && blankWhileEditing && handled && mayReadAgain && returnedFocus)
        #expect(after?.row == before.row)
        #expect(abs((after?.offset ?? .infinity) - before.offset) <= 1)
    }

    @Test func returningFromADistantConversationRestoresTheNeighbouringRoomsUnderThePointer() async throws {
        let open = try await OpenWindow.launch(rooms: 56, messages: 2)
        let list = open.session.list
        await open.scene.settle { list.rows.count >= 56 }
        let rooms = list.rows.compactMap { $0.item?.id }
        let original = try #require(rooms.dropFirst(10).first)
        let other = try #require(rooms.last)
        try await open.showRoomWithRows(original)
        let clip = try #require(list.table.enclosingScrollView?.contentView)
        func rowY(_ room: RoomId) throws -> CGFloat {
            let index = try #require(list.row(of: room))
            return list.table.rect(ofRow: index).minY - clip.bounds.minY
        }
        let start = try rowY(original) + clip.bounds.minY
        clip.scroll(to: CGPoint(x: 0, y: start - 160))
        let before = try rowY(original)
        try await open.showRoomWithRows(other)
        let away = try rowY(original)

        open.window.perform(.back)
        await open.scene.settle { open.session.shownRoom == original }
        let after = try rowY(original)
        await open.close()
        #expect(away < 0 && before > 0)
        #expect(abs(before - after) <= 1)
    }

    @Test func backReturnsToTheRowBeingReadAtItsOffsetAndForwardLandsOnTheLinkAgain() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        Self.scroll(controller, upBy: 260)
        let before = try #require(controller.timeline.readingPlace()?.anchors.first)

        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await Self.waitForLanding(Self.target, in: open)
        let atLink = Self.row(of: Self.target, in: controller) != nil
        controller.perform(.back)
        await open.scene.settle { controller.timeline.readingPlace()?.anchors.first?.row == before.row }
        let after = try #require(controller.timeline.readingPlace()?.anchors.first)
        let flashAfterBack = controller.timeline.searchJump
        controller.perform(.forward)
        await Self.waitForLanding(Self.target, in: open)
        let forward = Self.row(of: Self.target, in: controller)?.jumpFlash
        await open.close()

        #expect(atLink)
        #expect(after.row == before.row)
        #expect(abs(after.offset - before.offset) < 1, "\(after.offset) against \(before.offset)")
        #expect(flashAfterBack == nil, "Back flashes nothing")
        #expect(forward == .flashing)
    }

    /// Back after two jumps returns to each place in turn; every display of the model Back opened is recorded from its
    /// first, so one landing shows one place.
    @Test func backAfterTwoJumpsReturnsToEachPlaceInTurnLandingOnceEach() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        Self.scroll(controller, upBy: 260)
        let start = try #require(controller.timeline.readingPlace()?.anchors.first)
        controller.pane.navigate(DestinationParser.resolve(Self.farBack, in: open.account.key))
        await Self.waitForLanding(Self.target, in: open)
        Self.scroll(controller, upBy: -120)
        let afterFirst = try #require(controller.timeline.readingPlace()?.anchors.first)
        controller.pane.navigate(DestinationParser.resolve(Self.second, in: open.account.key))
        await Self.waitForLanding(Self.secondTarget, in: open)

        var firstBack: [TimelineRowID] = []
        let leftModel = controller.timeline.model.map(ObjectIdentifier.init)
        controller.perform(.back)
        await open.scene.settle {
            if controller.timeline.model.map(ObjectIdentifier.init) != leftModel, let top = controller.timeline.readingPlace()?.anchors.first?.row {
                firstBack.append(top)
            }
            return controller.timeline.readingPlace()?.anchors.first?.row == afterFirst.row
        }
        let back1 = try #require(controller.timeline.readingPlace()?.anchors.first)
        let flashAfterBack = controller.timeline.searchJump
        let historyBefore = controller.history.entries.map { "\($0.target) place \($0.place?.anchors.first.map { "\($0.row) \($0.offset)" } ?? "none") pinned \($0.place?.pinned ?? false)" }
        controller.perform(.back)
        await open.scene.settle { controller.timeline.readingPlace()?.anchors.first?.row == start.row }
        let back2 = try #require(controller.timeline.readingPlace()?.anchors.first)
        let landed = "model anchor \(String(describing: controller.timeline.model?.anchor)), history \(historyBefore), start \(start), back2 \(back2)"
        await open.close()

        #expect(Set(firstBack).count == 1, "the list landed once, on the place; it showed \(firstBack)")
        #expect(back1.row == afterFirst.row && abs(back1.offset - afterFirst.offset) < 1)
        #expect(flashAfterBack == nil, "Back to a place flashes nothing and lands on no message")
        #expect(back2.row == start.row && abs(back2.offset - start.offset) < 1, "\(landed)")
    }

    @Test func newMessagesArrivingWhileAwayDoNotMoveThePlaceBackReturnsTo() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        Self.scroll(controller, upBy: 260)
        let before = try #require(controller.timeline.readingPlace()?.anchors.first)
        controller.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!room1:fabric.test/$m1-3:fabric.test", in: open.account.key))
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }

        let syncs = open.scene.transport.count(.get, RoomLinksCompositionTests.syncPath)
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: Self.arrivals(in: open.rooms[0], count: 6))
        await time.advance(by: .seconds(31))
        await open.scene.settle { open.scene.transport.count(.get, RoomLinksCompositionTests.syncPath) >= syncs + 2 }
        controller.perform(.back)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && controller.timeline.readingPlace()?.anchors.first?.row == before.row }
        let after = try #require(controller.timeline.readingPlace()?.anchors.first)
        await open.close()

        #expect(after.row == before.row)
        #expect(abs(after.offset - before.offset) < 1, "\(after.offset) against \(before.offset)")
    }

    @Test func aPlaceWhoseMessageIsGoneReturnsToTheNearestRowStillThere() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 40)
        let timeline = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        let gone = try EventId("$gone:fabric.test")
        let kept = try EventId("$m0-12:fabric.test")
        let place = ReadingPlace(
            timeline: timeline, pinned: false,
            anchors: [
                ReadingPlace.Anchor(row: .item(.event(gone)), offset: 0, isGap: false),
                ReadingPlace.Anchor(row: .item(.event(kept)), offset: 40, isGap: false),
            ])

        let anchor = await MainWindowController.returnAnchor(of: place, in: open.session)
        await open.close()

        #expect(anchor == .around(kept))
    }

    @Test func backReturnsToTheThreadCardAndItsPlace() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 30)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let controller = open.window
        await open.scene.settle { controller.threadCard.timeline.readingPlace() != nil }
        let card = controller.threadCard.timeline
        let clip = card.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - 200)))
        card.scrollView.reflectScrolledClipView(clip)
        controller.window?.layoutIfNeeded()
        let before = try #require(card.readingPlace()?.anchors.first)
        let root = ThreadCardCompositionTests.root

        controller.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!room1:fabric.test", in: open.account.key))
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        controller.perform(.back)
        var sawReturnedCard = false
        var first: ReadingPlace.Anchor?
        await open.scene.settle {
            guard controller.split.isRightCardShown, case .thread(_, let shown) = controller.inspector.content, shown == root else {
                return false
            }
            let anchor = controller.threadCard.timeline.readingPlace()?.anchors.first
            if !sawReturnedCard {
                first = anchor
                sawReturnedCard = true
            }
            return anchor?.row == before.row
        }
        let reopened: EventId? = if case .thread(_, let shown) = controller.inspector.content { shown } else { nil }
        let state = "inspector \(controller.inspector.content), card shown \(controller.split.isRightCardShown), card rows \(controller.threadCard.timeline.displayed.count), card key \(String(describing: controller.threadCard.timeline.model?.key)), before \(before)"
        let after = try #require(controller.threadCard.timeline.readingPlace()?.anchors.first, "\(state)")
        await open.close()

        #expect(reopened == root)
        #expect(first?.row == before.row)
        #expect(first.map { abs($0.offset - before.offset) < 1 } == true)
        #expect(after.row == before.row)
        #expect(abs(after.offset - before.offset) < 1, "\(after.offset) against \(before.offset)")
    }

    /// Sidebar input can arrive in the selection's own turn, before the saved draft is on screen.
    @Test(arguments: [false, true])
    func returningThroughTheListAndSendingImmediatelyUsesTheSelectedText(listHasFocus: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 4)
        let shell = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        let saved = try #require(open.window.pane.composer)
        await open.scene.settle { saved.draftRestored }
        saved.textView.insertText("Meet at nine.", replacementRange: NSRange(location: 0, length: 0))
        saved.textView.setSelectedRange(NSRange(location: 8, length: 4))
        try await open.showRoomWithRows(open.rooms[1])

        open.session.open(open.rooms[0], origin: listHasFocus ? .selection : .pointer)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("5", shell, code: 23))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) { _ in true }
        let elsewhere = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        await open.close()

        #expect(sent?.content["body"] == "Meet at 5.")
        #expect(elsewhere.isEmpty)
    }

    /// Press Back and type in the same event turn. Neither the room we left nor the main conversation
    /// underneath a restored thread should acquire the reply, even transiently.
    @Test(arguments: [false, true])
    func typingOnTheHeelsOfBackReachesTheSavedCaret(thread: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        if thread {
            try await ThreadCardCompositionTests.openFromRepliesBar(open)
        } else {
            try await open.showRoomWithRows(open.rooms[0])
        }
        let original = try #require(thread ? controller.threadCard.composer : controller.pane.composer)
        await open.scene.settle { original.draftRestored && controller.timeline.readingPlace() != nil }
        original.textView.insertText("ac", replacementRange: NSRange(location: NSNotFound, length: 0))
        original.textView.setSelectedRange(NSRange(location: 1, length: 0))
        await open.openRoom(open.rooms[1])
        let leaving = try #require(controller.pane.composer)
        try #require(shell.makeFirstResponder(leaving.textView))

        controller.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("b", shell, code: 11))
        let transient = leaving.textView.string
        await open.scene.settle {
            let editor = thread ? controller.threadCard.composer : controller.pane.composer
            return open.session.shownRoom == open.rooms[0] && editor?.draftRestored == true && shell.returningComposer == nil
        }
        let destination = try #require(thread ? controller.threadCard.composer : controller.pane.composer)
        let current = destination.textView.string
        let main = controller.pane.composer?.textView.string
        let focused = shell.firstResponder === destination.textView
        await open.close()

        #expect(transient.isEmpty)
        #expect(current == "abc")
        #expect(main == (thread ? "" : "abc"))
        #expect(focused)
    }

    /// Both panes have drafts. Back must restore the writer as well as the two transcripts.
    @Test(arguments: [true, false])
    func typingAndSendingWithoutAPauseAfterBackKeepsTheRightParent(replying: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        let thread = try #require(controller.threadCard.composer)
        let room = try #require(controller.pane.composer)
        await open.scene.settle { room.draftRestored && thread.draftRestored && controller.threadCard.timeline.readingPlace() != nil }
        let caret = NSRange(location: NSNotFound, length: 0)
        let original = replying ? thread : room
        (replying ? room : thread).textView.insertText("unrelated", replacementRange: caret)
        original.textView.insertText("at ", replacementRange: caret)
        try #require(shell.makeFirstResponder(original.textView))
        await open.openRoom(open.rooms[1])
        let leaving = try #require(controller.pane.composer)
        try #require(shell.makeFirstResponder(leaving.textView))
        leaving.textView.insertText("keep", replacementRange: caret)

        controller.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("5", shell, code: 23))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) { $0.content["body"] == "at 5" }
        await open.scene.settle { controller.threadCard.composer?.draftRestored == true && controller.pane.composer?.draftRestored == true }
        let untouched = (replying ? controller.pane.composer : controller.threadCard.composer)?.textView.string
        let opened = controller.split.isRightCardShown
        let other = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        let kept = leaving.textView.string
        await open.close()

        #expect(sent?.thread == (replying ? .thread(root: ThreadCardCompositionTests.root) : .main))
        #expect(ThreadComposerCompositionTests.relation(of: sent)?["event_id"] == (replying ? .string(ThreadCardCompositionTests.root.rawValue) : nil))
        #expect(opened && untouched == "unrelated")
        #expect(other.isEmpty)
        #expect(kept == "keep")
    }

    /// A second navigation in the same turn cancels the outstanding return, including its queued typing.
    @Test func changingDirectionNeverReplaysTypingInTheNextRoom() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 5)
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        try await open.showRoomWithRows(open.rooms[1])
        let leaving = try #require(controller.pane.composer)
        try #require(shell.makeFirstResponder(leaving.textView))

        controller.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("x", shell, code: 7))
        let held = shell.returningComposer != nil
        controller.perform(.forward)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("z", shell, code: 6))
        await open.scene.settle { shell.returningComposer == nil && controller.pane.composer?.draftRestored == true }
        let current = controller.pane.composer?.textView.string
        let room = open.session.shownRoom
        await open.close()

        #expect(held)
        #expect(room == open.rooms[1])
        #expect(current == "z")
    }

    /// A `/sync` answer bringing `count` new messages from Alice to `room`, at its live end.
    static func arrivals(in room: RoomId, count: Int) -> String {
        let events = (0..<count).map { index in
            #"{"event_id":"$arrived\#(index):fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(1_700_009_000_000 + index),"content":{"msgtype":"m.text","body":"arrived \#(index)"}}"#
        }
        return #"{"next_batch":"s-arrivals","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(events.joined(separator: ","))],"limited":false}}}}}"#
    }

    /// The row view the timeline shows for `event`, if the table made one.
    static func row(of event: EventId, in controller: MainWindowController) -> TimelineRowView? {
        SearchNavigationTests.rowView(of: event, in: controller.timeline)
    }

    /// Scrolls the conversation `points` up from where it stands.
    static func scroll(_ controller: MainWindowController, upBy points: CGFloat) {
        let clip = controller.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, clip.bounds.minY - points)))
        controller.timeline.scrollView.reflectScrolledClipView(clip)
        controller.window?.layoutIfNeeded()
    }

    /// A left mouse-down in the middle of `view`, made for the view and never posted.
    static func click(in view: NSView, of window: NSWindow) throws -> NSEvent {
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        return event
    }
}
