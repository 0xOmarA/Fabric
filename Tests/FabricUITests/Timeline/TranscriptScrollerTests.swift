import AppKit
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The transcript's scroller shows for the person only (DECISIONS "Motion" rule 3; the owner's recording of 2026-11-24, a
/// scroller flashing at every conversation switch): a conversation opening at its place and the app's own scrolls leave
/// it undrawn, its opacity held at zero, while it stays in place for VoiceOver and the window checks; a wheel scroll by the
/// person draws it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptScrollerTests {
    /// The first page must be on its way before a fast scroll reaches the usual 1.5-screen margin.
    @Test func fastScrollRequestsTheGapAheadOnlyOnce() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!sweep:example.org")
        try await store.join(room, name: "History", members: [ListsStore.alice])
        let messages = (0..<90).map { ListsMessage("$m\($0)", in: room, body: "message \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) }
        try await store.syncLimited(messages, prevBatch: "older")
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        _ = await window.settle(model)
        let timeline = window.timeline
        let clip = timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 2 * clip.bounds.height))
        func scroll(_ delta: Int32) throws {
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
            timeline.scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        }
        try scroll(8)
        try scroll(-120)
        #expect(timeline.statistics.gapRequests == 0)
        try scroll(120)
        try scroll(120)
        #expect(timeline.statistics.gapRequests == 1)
        window.close()
        await store.release()
    }

    /// Forty messages open at their newest, the app scrolls to the live edge and to a row: the scroller is not drawn; a
    /// person's wheel scroll over the transcript draws it.
    @Test func onlyThePersonsScrollDrawsTheScroller() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!scroller:example.org")
        try await store.join(room, name: "Scroller", members: [ListsStore.alice])
        try await store.sync((0..<40).map { ListsMessage("$m\($0)", in: room, body: "message number \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) })
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let timeline = window.timeline
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 40, wheel2: 0, wheel3: 0))
        wheel.location = CGPoint(x: 200, y: 200)
        let event = try #require(NSEvent(cgEvent: wheel))

        let opened = (timeline.scroller.showsForPerson, timeline.scroller.alphaValue, timeline.scrollView.verticalScroller === timeline.scroller)
        // Even when the system prefers a permanent scrollbar, it mustn't take width from the transcript.
        let width = timeline.scrollView.contentView.bounds.width
        timeline.scrollView.scrollerStyle = .legacy
        timeline.scrollView.tile()
        let style = (TimelineScroller.isCompatibleWithOverlayScrollers, timeline.scrollView.scrollerStyle)
        let tiledWidth = timeline.scrollView.contentView.bounds.width
        timeline.scrollToLiveEdge()
        _ = timeline.scrollToTop(of: timeline.displayed[5].id)
        let appScrolled = (timeline.scroller.showsForPerson, timeline.scroller.alphaValue)
        timeline.scrollView.scrollWheel(with: event)
        let personScrolled = (timeline.scroller.showsForPerson, timeline.scroller.alphaValue)
        window.close()
        await store.release()

        #expect(opened.0 == false && opened.1 == 0 && opened.2, "\(opened)")
        #expect(style.0 && style.1 == .overlay, "\(style)")
        #expect(width > 0 && width == tiledWidth)
        #expect(appScrolled.0 == false && appScrolled.1 == 0, "\(appScrolled)")
        #expect(personScrolled.0 && personScrolled.1 > 0, "\(personScrolled)")
    }
}
