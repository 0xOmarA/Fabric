import AppKit
import FabricCore
import FabricRuntime
import FabricTestTime
import FabricUI
import Testing

/// Focus over every timeline the window shows (DESIGN.md 3.27.5, 4.4's H1): the conversation card's history, the thread
/// card's thread and the search preview card's conversation each report into their own slot of the publisher, and PN's
/// focus rule (PN 1.7.9) holds for any of them at its live edge.
///
/// Weaker oracle than the production window: the slots are reported by hand, since the thread card and the search
/// preview are W14.6's and W14.18's; the facts and the predicate are the production ones on a manual clock.
@MainActor
struct AttentionSlotsTests {
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The conversation the conversation card shows.
    static let shown = try! RoomId("!shown:example.org")
    /// The conversation the search preview shows.
    static let previewed = try! RoomId("!previewed:example.org")
    /// The thread the thread card shows.
    static let openThread = ThreadSelection.thread(root: try! EventId("$open"))
    /// Another thread of the shown conversation.
    static let otherThread = ThreadSelection.thread(root: try! EventId("$other"))

    /// A message in the shown conversation, a reply in the open thread and a message in the search preview's conversation
    /// at its live edge are focused, so they post nothing; a reply in another thread of the shown conversation is not.
    /// With the preview scrolled away from its live edge and the conversation card on another tab (its timeline
    /// reported gone) only the open thread stays focused, and after 5 minutes without input nothing is.
    @Test func focusCoversEveryVisibleTimeline() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let publisher = AttentionPublisher(scheduler: GalleryFrames(), clock: clock, sink: RecordingAttentionSink())
        publisher.windowChanged(.keyAndVisible)
        publisher.recordInput()
        let focused = { (room: RoomId, thread: ThreadSelection) in
            publisher.facts.refreshingLastInput(idle: .seconds(3_600), at: clock.now())
                .isFocused(account: Self.account, room: room, thread: thread, at: clock.now())
        }

        // Act
        publisher.timelineChanged(.showing(Self.timeline(Self.shown, .main, .visible)))
        publisher.timelineChanged(.showing(Self.timeline(Self.shown, Self.openThread, .visible)), in: .thread)
        publisher.timelineChanged(.showing(Self.timeline(Self.previewed, .main, .visible)), in: .searchPreview)
        let allShown = [focused(Self.shown, .main), focused(Self.shown, Self.openThread), focused(Self.previewed, .main), focused(Self.shown, Self.otherThread)]
        publisher.timelineChanged(.showing(Self.timeline(Self.previewed, .main, .scrolledAway)), in: .searchPreview)
        publisher.timelineChanged(.none)
        let filesTab = [focused(Self.shown, .main), focused(Self.shown, Self.openThread), focused(Self.previewed, .main)]
        await time.advance(by: .seconds(301))
        let idle = focused(Self.shown, Self.openThread)

        // Assert
        #expect(allShown == [true, true, true, false])
        #expect(filesTab == [false, true, false])
        #expect(idle == false)
    }

    /// While the window shows a search result as a preview (the arrow keys or one click), the conversation card's and the
    /// thread card's timelines are published as previews: the focus rule still holds for them (a conversation on screen
    /// posts nothing), but the receipt gate finds nothing to receipt however long Bob's message shows. Once the preview
    /// ends (Return opened the result), the gate waits a whole dwell from then before it receipts that message: the
    /// seconds it showed only as a preview do not count.
    @Test func aSearchPreviewIsFocusedAndNeverReceipted() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = TimeSourceInstantClock(time.timeSource)
        let publisher = AttentionPublisher(scheduler: GalleryFrames(), clock: clock, sink: RecordingAttentionSink())
        publisher.windowChanged(.keyAndVisible)
        publisher.recordInput()
        let bobs = VisibleRowFact(event: EventKey(room: Self.previewed, event: try! EventId("$bob")), visibleSince: clock.now(), authorship: .otherUser)
        let seen = { publisher.facts.refreshingLastInput(idle: .zero, at: clock.now()) }

        // Act
        publisher.showsSearchPreview = true
        publisher.timelineChanged(.showing(VisibleTimeline(account: Self.account, room: Self.previewed, thread: .main, liveEdge: .visible, rows: [bobs])))
        publisher.timelineChanged(.showing(Self.timeline(Self.previewed, Self.openThread, .visible)), in: .thread)
        await time.advance(by: AttentionFacts.seenDwell * 5)
        let previewing = seen()
        let gateWhilePreviewing = ReceiptGate.evaluate(previewing, at: clock.now()).target
        publisher.showsSearchPreview = false
        let gateAtOpening = ReceiptGate.evaluate(seen(), at: clock.now()).target
        await time.advance(by: AttentionFacts.seenDwell + .milliseconds(1))
        let gateAfterADwell = ReceiptGate.evaluate(seen(), at: clock.now()).target

        // Assert
        guard case .app(let app) = previewing else {
            Issue.record("no app facts while previewing: \(previewing)")
            return
        }
        #expect(app.timeline == .none)
        #expect(app.alsoShown.isEmpty)
        #expect(app.previewed.map(\.room) == [Self.previewed, Self.previewed])
        #expect(previewing.isFocused(account: Self.account, room: Self.previewed, thread: .main, at: clock.now()))
        #expect(gateWhilePreviewing == .none)
        #expect(gateAtOpening == .none)
        guard case .event(let target) = gateAfterADwell else {
            Issue.record("no receipt a dwell after opening: \(gateAfterADwell)")
            return
        }
        #expect(target.event.event == (try! EventId("$bob")))
    }

    /// A timeline of the account at `edge`, with no rows.
    static func timeline(_ room: RoomId, _ thread: ThreadSelection, _ edge: LiveEdgeVisibility) -> VisibleTimeline {
        VisibleTimeline(account: account, room: room, thread: thread, liveEdge: edge, rows: [])
    }
}
