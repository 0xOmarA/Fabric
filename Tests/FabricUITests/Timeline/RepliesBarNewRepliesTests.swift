import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// The replies bar under a root says how many replies are new where the person reads (the owner's report R18): "1 new
/// reply" while a thread the account follows has an unread reply, the count of replies once the thread is read. The
/// words change in the count's own place, so the root's row keeps its height and no other row changes height, gets
/// another view or changes a pixel in any frame between (a row configured again that draws the same is no change a
/// person sees: the account's own reply, which reads the thread, reaches every row's configuration).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RepliesBarNewRepliesTests {
    /// The room.
    static let room = try! RoomId("!bar:example.org")

    /// The account's message with Alice's reply in its thread, under twenty messages; the account answers in the thread
    /// (its own reply reads it): the bar goes from "1 new reply" to "2 replies", frame by frame without a height change.
    @Test func theBarSaysHowManyRepliesAreNewAndKeepsItsRowsHeightWhenTheThreadIsRead() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Bar", members: [ListsStore.alice])
        let root = try EventId("$root")
        _ = try await store.sync(
            TimelineWorkTests.messages(20, in: Self.room) + [
                ListsMessage("$root", in: Self.room, from: ListsStore.me, body: "Offsite agenda", at: 1_700_000_200_000),
                Self.threadReply("$reply", from: ListsStore.alice, body: "Count me in", at: 1_700_000_201_000),
                ListsMessage("$after", in: Self.room, from: ListsStore.alice, body: "Lunch at noon", at: 1_700_000_202_000),
            ])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        await window.run { Self.bar(of: root, in: window)?.unread == .unread(1) }
        let newWords = Self.bar(of: root, in: window)?.countText
        let probe = RowRedrawProbe(timeline: window.timeline, root: window.window.contentView ?? window.timeline.view)
        let rootRow = TimelineRowID.item(.event(root))
        let height = Self.rowView(of: root, in: window)?.frame.height
        var heights: [CGFloat?] = []
        var findings: [String] = []

        // Act
        _ = try await store.sync([Self.threadReply("$mine", from: ListsStore.me, body: "Booked", at: 1_700_000_203_000)])
        var before = probe.shot()
        for _ in 0..<80 {
            if window.scheduler.state == .paused, Self.bar(of: root, in: window)?.unread == .read {
                break
            }
            await window.frames.untilRunning()
            window.frames.refresh()
            window.layout()
            let after = probe.shot()
            findings += probe.changes(from: before, to: after, exempt: [rootRow]).filter { !$0.hasSuffix("was configured again") }
            heights.append(Self.rowView(of: root, in: window)?.frame.height)
            before = after
        }
        let readWords = Self.bar(of: root, in: window)?.countText
        await store.release()

        // Assert
        #expect(newWords == "1 new reply")
        #expect(readWords == "2 replies")
        #expect(height != nil && heights.allSatisfy { $0 == height }, "the root's row was \(String(describing: height)) high, then \(heights)")
        #expect(findings.isEmpty, "\(findings)")
    }

    /// The root's message says to VoiceOver what its bar shows (the owner's R18, row B43): "1 new reply" while the
    /// thread the account follows has an unread reply, "2 replies in thread" once the account's own reply reads it. The
    /// message's label said only how many replies the thread had, so a person who cannot see the bar never heard of new
    /// replies.
    @Test func theRootsMessageSaysTheRepliesAreNewAsItsBarDoes() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Bar", members: [ListsStore.alice])
        let root = try EventId("$root")
        _ = try await store.sync([
            ListsMessage("$root", in: Self.room, from: ListsStore.me, body: "Offsite agenda", at: 1_700_000_200_000),
            Self.threadReply("$reply", from: ListsStore.alice, body: "Count me in", at: 1_700_000_201_000),
            ListsMessage("$after", in: Self.room, from: ListsStore.alice, body: "Lunch at noon", at: 1_700_000_202_000),
        ])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        await window.run { Self.bar(of: root, in: window)?.unread == .unread(1) }
        let unreadLabel = Self.rowView(of: root, in: window)?.accessibilityLabel() ?? ""

        // Act
        _ = try await store.sync([Self.threadReply("$mine", from: ListsStore.me, body: "Booked", at: 1_700_000_203_000)])
        await window.run { Self.bar(of: root, in: window)?.unread == .read }
        let readLabel = Self.rowView(of: root, in: window)?.accessibilityLabel() ?? ""
        await store.release()

        // Assert
        #expect(unreadLabel.contains("1 new reply") && !unreadLabel.contains("in thread"), "while unread: “\(unreadLabel)”")
        #expect(readLabel.contains("2 replies in thread") && !readLabel.contains("new repl"), "once read: “\(readLabel)”")
    }

    /// A reply in the thread of `$root` from `sender`, as a client without thread-aware replies sends it.
    static func threadReply(_ id: String, from sender: UserId, body: String, at timestamp: Int64) -> ListsMessage {
        ListsMessage(
            id, in: room, from: sender, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// The loaded row view of `event`'s row.
    static func rowView(of event: EventId, in window: TimelineWindow) -> TimelineRowView? {
        guard let index = window.timeline.displayed.firstIndex(where: { $0.shownEvent == event }) else {
            return nil
        }
        return window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }

    /// The replies bar of `event`'s row.
    static func bar(of event: EventId, in window: TimelineWindow) -> RepliesBarView? {
        var pending: [NSView] = rowView(of: event, in: window).map { [$0] } ?? []
        while let view = pending.popLast() {
            if let bar = view as? RepliesBarView {
                return bar
            }
            pending += view.subviews
        }
        return nil
    }
}
