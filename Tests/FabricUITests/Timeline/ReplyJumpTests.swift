import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricUI

@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReplyJumpTests {
    /// An arrival still sliding into view must not take back the scroll from
    /// someone reading earlier messages. Leave a way back to the unseen reply.
    @Test(arguments: [(MotionSetting.standard, false), (.reduced, false), (.standard, true)])
    func readingDuringAnArrivalTakesPriority(_ motion: MotionSetting, reader: Bool) async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!entrance:example.org")
        try await store.join(room, name: "Front desk", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(40, in: room))
        let window = TimelineWindow(
            store: store, manualMotion: true, options: .fixed(DisplayOptions(motion: motion)), screenReader: SwitchedScreenReader(running: reader))
        let model = await window.show(room)
        _ = await window.settle(model)
        let timeline = window.timeline
        timeline.scrollToLiveEdge()
        let clip = timeline.scrollView.contentView
        try await TranscriptControllerTests.arrive(["$guest"], in: room, store: store, window: window)
        let start = clip.bounds.minY
        await window.time.advance(by: .milliseconds(30))
        window.frames.refresh()
        if motion == .standard && !reader {
            #expect(clip.bounds.minY > start && !timeline.isPinnedToLiveEdge)
            clip.scroll(to: CGPoint(x: 0, y: start - 90))
            let anchor = try #require(window.visibleOffsets().first { $0.value.offset > 60 && $0.value.offset < clip.bounds.height - 30 })
            await window.time.advance(by: .milliseconds(300))
            window.frames.refresh()
            #expect(window.visibleOffsets()[anchor.key]?.offset == anchor.value.offset)
            #expect(timeline.jumpPillCount == 1)
        } else {
            #expect(timeline.isPinnedToLiveEdge && clip.bounds.minY == start)
        }
        window.close()
        await store.release()
    }

    @Test func loadedMessageLinkFlashesWithoutAnimatedScrollingUnderReduceMotion() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!reduced:example.org")
        let event = try EventId("$message0:example.org")
        try await store.join(room, name: "Messages", members: [ListsStore.alice])
        try await store.sync((0..<25).map { index in
            ListsMessage("$message\(index):example.org", in: room, body: "Message \(index)", at: 1_700_000_000_000 + Int64(index) * 1_000)
        })
        let window = TimelineWindow(store: store, manualMotion: true, options: .fixed(DisplayOptions(motion: .reduced)))
        let model = await window.show(room)
        _ = await window.settle(model)
        let timeline = window.timeline
        timeline.scrollToLiveEdge()

        let landed = timeline.jumpToLoadedMessage(event)
        window.frames.refresh()
        let phase = timeline.searchJump?.phase
        let animating = timeline.isAnimatingMessageLanding
        await window.time.advance(by: MotionToken.jumpFlash.duration)
        let ended = timeline.searchJump?.phase
        window.close()
        await store.release()

        #expect(landed)
        #expect(!animating)
        #expect(phase == .flashing)
        #expect(ended == .ended)
    }

    @Test(arguments: [false, true])
    func clickingReplyContextScrollsToTheOriginalAndFlashesIt(wideGap: Bool) async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!reply:example.org")
        let original = try EventId("$original:example.org")
        let reply = try EventId("$reply:example.org")
        try await store.join(room, name: "Replies", members: [ListsStore.alice])
        let start: Int64 = 1_700_000_100_000
        let middle = (0..<(wideGap ? 24 : 0)).map { index in
            ListsMessage("$middle\(index):example.org", in: room, body: "Message \(index)", at: start + Int64(index + 1) * 60_000)
        }
        try await store.sync(
            [ListsMessage(original.rawValue, in: room, body: "The original", at: start)] + middle + [
                ListsMessage(
                    reply.rawValue, in: room, from: ListsStore.me, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"The reply","m.relates_to":{"m.in_reply_to":{"event_id":"$original:example.org"}}}"#,
                    at: start + 1_800_000)
            ])
        let window = TimelineWindow(store: store, manualMotion: true)
        let model = await window.show(room)
        let timeline = window.timeline
        _ = await window.settle(model)
        let replyIndex = try #require(timeline.index(of: .item(.event(reply))))
        let originalIndex = try #require(timeline.index(of: .item(.event(original))))
        timeline.scrollToLiveEdge()
        let row = try #require(timeline.table.rowView(atRow: replyIndex, makeIfNecessary: true) as? TimelineRowView)
        row.layoutSubtreeIfNeeded()
        let label = row.replyContext
        let point = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        #expect(label.acceptsFirstMouse(for: down))
        #expect(!label.mouseDownCanMoveWindow)

        let clip = timeline.scrollView.contentView
        let before = clip.bounds.minY
        label.mouseDown(with: down)
        label.mouseUp(with: up)
        if wideGap {
            #expect(clip.bounds.minY == before)
            await window.time.advance(by: .milliseconds(75))
            window.frames.refresh()
            #expect(clip.bounds.minY < before && clip.bounds.minY > 0)
            #expect(timeline.searchJump == nil)
            await window.time.advance(by: MotionToken.standard.duration)
            window.frames.refresh()
        } else {
            #expect(clip.bounds.minY == before)
        }

        let landed = try #require(timeline.table.rowView(atRow: originalIndex, makeIfNecessary: true) as? TimelineRowView)
        let originalRect = timeline.table.rect(ofRow: originalIndex)
        #expect(clip.documentVisibleRect.contains(CGPoint(x: originalRect.midX, y: originalRect.midY)))
        #expect(timeline.searchJump?.event == original)
        #expect(landed.showsJumpBar)
        #expect(timeline.table.selectedRow == -1)
        await window.time.advance(by: MotionToken.jumpFlash.duration)
        #expect(timeline.searchJump?.phase == .ended)
        #expect(!landed.showsJumpBar)
        window.close()
        await store.release()
    }
}
