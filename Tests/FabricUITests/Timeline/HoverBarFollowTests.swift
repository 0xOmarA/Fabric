import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The hover bar follows its message without a pointer move: when the bar moves under a still pointer, its cells' hover
/// fill follows where the pointer is; when the bar's message changes under it (a reaction arrives), the bar shows what
/// the message now holds. Each test walks the pointer through the real rows and bar (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverBarFollowTests {
    @Test func movingPastAnotherMessageWhileChoosingAReactionKeepsTheChosenAuthor() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        var point = scene.inLowerRowAwayFromBar
        timeline.pointerSource = { point }
        pointer.move(to: point)
        try #require(scene.state() == scene.hoveredLower)
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen)
        picker.show(from: timeline.hoverBar, placement: .reaction(rect: nil))
        let dismiss = timeline.holdForReaction(on: scene.lower.id)
        let upper = scene.upperRowFrame()
        point = CGPoint(x: upper.minX + 60, y: upper.midY)
        pointer.move(to: point)
        timeline.pauseReadingHover()
        #expect(scene.state() == scene.hoveredLower)
        #expect(timeline.pointerPlace(at: point, crossing: nil) == .row(scene.lower.id))
        picker.close()
        dismiss()
        point.x += 3
        pointer.move(to: point)
        #expect(scene.state() == scene.hoveredUpper)
        await scene.close()
    }

    @Test func typingClearsIncidentalActionsButKeepsAButtonAlreadyUnderThePointer() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        var point = scene.inLowerRowAwayFromBar
        timeline.pointerSource = { point }
        pointer.move(to: point)
        try #require(timeline.hoveredItem == scene.lower.id)
        timeline.pauseReadingHover()
        timeline.pointerRested()
        #expect(timeline.hoverBar.isHidden && timeline.hoveredItem == nil)

        point.x += 2
        pointer.move(to: point)
        let reply = try scene.cellFrame(.reply)
        point = CGPoint(x: reply.midX, y: reply.midY)
        pointer.move(to: point)
        timeline.pauseReadingHover()
        #expect(scene.hitCell(at: point) == .reply)
        _ = pointer.press(at: point)
        let action = scene.window.actions.performed.last
        await scene.close()
        #expect(action == PerformedAction(action: .reply, row: scene.lower.id))
    }

    @Test(arguments: [false, true])
    func removingAMessageCannotTransferReplyToAnotherSender(removesTarget: Bool) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        scene.scroll(by: 120)
        let row = scene.lowerRowFrame()
        pointer.move(to: CGPoint(x: row.minX + 86, y: row.midY))
        let button = try scene.cellFrame(.replyInThread)
        let point = CGPoint(x: button.midX, y: button.midY)
        pointer.move(to: point)
        timeline.pointerSource = { point }
        try #require(!timeline.isPinnedToLiveEdge && scene.hitCell(at: point) == .replyInThread)
        let removed = removesTarget ? scene.lower : scene.upper
        let event = try #require(removed.shownEvent)
        let author = try #require(TimelineRowHeader.header(of: removed.content)?.sender)
        try await scene.window.store.sync([
            ListsMessage("$remove", in: try RoomId("!reach:example.org"), from: author, type: "m.room.redaction",
                         content: #"{"redacts":"\#(event.rawValue)"}"#, at: 1_699_968_000_000)
        ])
        await scene.window.run { !timeline.displayed.contains(removed) }
        scene.window.layout()
        let under = scene.hitCell(at: point)
        let message = timeline.hoveredItem
        await scene.close()

        #expect(under == (removesTarget ? nil : .replyInThread))
        #expect(message == (removesTarget ? nil : scene.lower.id))
    }

    @Test func narrowingTheTranscriptClearsADisplacedBarInTheSameFrame() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let cell = try scene.cellFrame(.reply)
        let position = CGPoint(x: cell.midX, y: cell.midY)

        pointer.move(to: position)
        timeline.pointerSource = { position }

        #expect(!timeline.hoverBar.isHidden)
        let size = timeline.view.frame.size
        timeline.changingPane {
            scene.window.window.setContentSize(CGSize(width: size.width - 210, height: size.height))
            scene.window.layout()
        }
        scene.window.layout()
        let gone = timeline.hoverBar.isHidden && timeline.hoveredItem == nil && timeline.hoverExit == nil
        await scene.close()
        #expect(gone)
    }

    /// The user is reaching for Reply while traffic arrives. The timeline receives the new rows
    /// immediately. Moving away resumes following unless they scrolled to read the history.
    @Test(arguments: [false, true])
    func newMessagesKeepTheActionUnderThePointer(scrolling: Bool) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let cell = try scene.cellFrame(.reply)
        var position = CGPoint(x: cell.midX, y: cell.midY)
        pointer.move(to: position)
        timeline.pointerSource = { position }
        try #require(timeline.followsLiveEdge && scene.hitCell(at: position) == .reply)
        let room = try RoomId("!reach:example.org")
        for i in 1...2 {
            let event = try EventId("$landing\(i)")
            try await scene.window.store.sync([
                ListsMessage(event.rawValue, in: room, from: ListsStore.bob, body: "One more thought \(i)",
                             at: 1_699_968_000_000 + Int64(i) * 1000)
            ])
            await scene.window.run { timeline.displayed.contains { $0.id == .item(.event(event)) } }
            scene.window.layout()
            let after = try scene.cellFrame(.reply)
            #expect(abs(after.midY - cell.midY) < 0.5)
            #expect(timeline.hoveredItem == scene.lower.id && scene.hitCell(at: position) == .reply)
            #expect(timeline.jumpPillCount == i)
        }
        if scrolling { scene.scroll(by: 100) }
        position = CGPoint(x: -30, y: -30)
        pointer.move(to: position)
        scene.window.layout()
        #expect(timeline.isPinnedToLiveEdge == !scrolling)
        #expect((timeline.jumpPillCount == nil) == !scrolling)
        await scene.close()
    }

    @Test(arguments: [false, true])
    func writingAfterAReactionFollowsNewMessagesEvenWithThePointerStillParked(typingFirst: Bool) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let room = try RoomId("!reach:example.org")
        let source = try #require(scene.lower.shownEvent)
        let row = try #require(scene.row(scene.lower))
        try await scene.window.store.sync([
            ListsMessage("$own", in: room, from: ListsStore.me, type: "m.reaction",
                         content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(source.rawValue)","key":"👍"}}"#, at: 1_699_968_000_000)
        ])
        await scene.window.run { !row.pills.buttons.isEmpty }
        scene.window.layout()
        let pill = try #require(row.pills.buttons.first)
        let point = pill.convert(CGPoint(x: pill.bounds.midX, y: pill.bounds.midY), to: nil)
        timeline.pointerSource = { point }
        PointerPath(window: scene.window.window).move(to: point)
        try #require(timeline.actionUnderPointer() == scene.lower.id && timeline.followsLiveEdge)
        if typingFirst { timeline.pauseReadingHover() }
        let next = try EventId("$next")
        try await scene.window.store.sync([
            ListsMessage(next.rawValue, in: room, from: ListsStore.alice, body: "The doors have moved", at: 1_699_968_001_000)
        ])
        await scene.window.run { timeline.displayedItem(of: next) != nil }
        if !typingFirst {
            #expect(timeline.jumpPillCount == 1 && timeline.actionUnderPointer() == scene.lower.id)
            timeline.pauseReadingHover()
        }
        scene.window.layout()
        #expect(timeline.followsLiveEdge && timeline.jumpPillCount == nil)
        await scene.close()
    }

    @Test(arguments: [false, true])
    func addingAReactionAtTheBottomDoesNotLoseTheNextMessage(own: Bool) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let last = try #require(timeline.displayed.last)
        let event = try #require(last.shownEvent)
        let pointer = PointerPath(window: scene.window.window)
        let row = scene.frame(of: last)
        pointer.move(to: CGPoint(x: row.midX, y: row.midY))
        let cell = try scene.cellFrame(.addReaction)
        var position = CGPoint(x: cell.midX, y: cell.midY)
        pointer.move(to: position)
        timeline.pointerSource = { position }
        try #require(timeline.followsLiveEdge && scene.hitCell(at: position) == .addReaction)
        try await scene.window.store.sync([
            ListsMessage(
                "$reaction", in: try RoomId("!reach:example.org"), from: own ? ListsStore.me : ListsStore.alice, type: "m.reaction",
                content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(event.rawValue)","key":"🙏"}}"#, at: 1_699_968_000_000)
        ])
        await scene.window.run { timeline.displayed.last != last }
        scene.window.layout()
        if own {
            #expect(timeline.followsLiveEdge)
        } else {
            #expect(scene.hitCell(at: position) == .addReaction)
            #expect(timeline.jumpPillCount == nil)
        }
        position = CGPoint(x: -30, y: -30)
        pointer.move(to: position)
        scene.window.layout()
        #expect(timeline.followsLiveEdge)
        await scene.close()
    }

    @Test(arguments: [false, true])
    func aReactionPickerKeepsItsMessageStillUntilDismissed(scrolling: Bool) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        let origin = scene.lowerRowFrame().minY
        let close = timeline.holdForReaction(on: scene.lower.id)
        let room = try RoomId("!reach:example.org")
        for i in 1...2 {
            let event = try EventId("$after-picker-\(i)")
            try await scene.window.store.sync([
                ListsMessage(event.rawValue, in: room, from: ListsStore.bob, body: "Another message \(i)",
                             at: 1_699_968_000_000 + Int64(i) * 1000)
            ])
            await scene.window.run { timeline.displayedItem(of: event) != nil }
            scene.window.layout()
            PointerPath(window: scene.window.window).move(to: CGPoint(x: 20, y: 42 + 10 * i))
            #expect(abs(scene.lowerRowFrame().minY - origin) < 0.5)
            #expect(timeline.jumpPillCount == i)
        }

        if scrolling { scene.scroll(by: 100) }
        let position = timeline.scrollView.contentView.bounds.origin
        close()
        scene.window.layout()
        if scrolling { #expect(timeline.scrollView.contentView.bounds.origin == position) }
        #expect(timeline.isPinnedToLiveEdge == !scrolling)
        #expect((timeline.jumpPillCount == nil) == !scrolling)
        await scene.close()
    }

    /// The pointer rests on the bar's Reply cell, which draws its hover fill; the bar then moves to another message
    /// without the pointer moving (as when ↑ selects the message above from the keyboard): the Reply cell, now away from
    /// the pointer, draws no fill.
    @Test func cellFillFollowsThePointerWhenTheBarMovesUnderIt() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let replyFrame = try scene.cellFrame(.reply)
        let onReply = CGPoint(x: replyFrame.midX, y: replyFrame.minY + 4)
        pointer.move(through: [CGPoint(x: replyFrame.midX, y: replyFrame.minY - 2), onReply])
        let reply = try #require(timeline.hoverBar.button(for: .reply))
        let filledBefore = reply.isHovered
        let upperRow = try #require(scene.row(scene.upper))

        timeline.hoverChanged(upperRow, hovering: true)
        scene.window.layout()
        let moved = (bar: timeline.hoveredItem, frame: reply.convert(reply.bounds, to: nil), filled: reply.isHovered)
        await scene.close()

        #expect(filledBefore, "the cell under the pointer draws its fill")
        #expect(moved.bar == scene.upper.id && !moved.frame.contains(onReply), "the bar moved off the pointer: \(moved.frame)")
        #expect(!moved.filled, "the Reply cell away from the pointer draws no fill")
    }

    /// Opening several conversations can evict the current room's typeset
    /// lines before the room's power levels arrive.
    @Test func refreshingReactionPermissionsKeepsTheVisibleMessage() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, ownReaction: "👀")
        let timeline = scene.window.timeline
        let message = try #require(scene.row(scene.upper))
        let lines = try #require(message.textView.text)
        let key = try #require(timeline.model?.key)
        let width = try #require(timeline.layoutWidth)
        let layout = scene.window.textLayout
        let row = try #require(layout.textRow(for: scene.upper, width: width))
        for index in 1...PreparedTextCache.rooms {
            let room = try RoomId("!other\(index):example.org")
            scene.window.prepared.store(lines, for: row.key, in: TimelineKey(account: key.account, room: room, thread: .main))
        }
        #expect(layout.preparedText(of: scene.upper, in: key, width: width) == nil)
        let before = try WhoReactedTests.context(room: .notRead)
        try #require(TimelineRowView.drawsWhatItOffers(scene.upper, changedFrom: before, to: timeline.rowContext))
        timeline.followActions(from: before)
        let kept = message.textView.text === lines
        await scene.close()
        #expect(kept)
    }

    /// The pointer hovers a message the account has not reacted to; the account's 👀 on it then arrives (from this or
    /// another of the account's devices): the bar over it draws 👀 pressed and the message keeps its hover, with no
    /// pointer move.
    @Test func reactionArrivingForTheHoveredMessageDrawsPressed() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight)
        let window = scene.window
        let pointer = PointerPath(window: window.window)
        let upper = scene.upperRowFrame()
        pointer.move(to: CGPoint(x: upper.midX, y: upper.maxY - 4))
        let before = (state: scene.state(), pressed: scene.pressedEmoji())

        try await window.store.sync([
            ListsMessage(
                "$own", in: try RoomId("!reach:example.org"), from: ListsStore.me, type: "m.reaction",
                content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m0","key":"👀"}}"#, at: 1_699_951_000_000)
        ])
        await window.run {
            let item = window.timeline.displayed.first { $0.id == scene.upper.id }
            return item.map { TimelineRowHeader.header(of: $0.content)?.reactions.isEmpty == false } == true
        }
        let after = (state: scene.state(), pressed: scene.pressedEmoji())
        await scene.close()

        #expect(before.state == scene.hoveredUpper && before.pressed.isEmpty, "\(before)")
        #expect(after.state == scene.hoveredUpper, "\(after.state)")
        #expect(after.pressed == ["👀"], "\(after.pressed)")
    }
}
