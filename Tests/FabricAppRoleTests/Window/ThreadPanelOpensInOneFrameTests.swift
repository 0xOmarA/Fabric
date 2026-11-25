import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The owner's report of 2026-11-24: on "2 replies" the transcript took its narrow width at once while the thread panel
/// slid in over about 300 ms, the transcript cross-faded its old and new rows, the opened message moved by about 25 pt
/// and came back, and the panel's rows arrived while it slid. Slack's Mac app animates none of it. The window is read in
/// the turn the press or the close happens, after the one layout pass a display cycle runs before it draws: every part
/// must already be where it rests, with no layer animation attached, and the message must stand where it stood. The
/// conversation is longer than its pane, as the owner's was: one that fits its pane sits at the pane's foot, as Slack's
/// does, and its rows move up together when they rewrap taller.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadPanelOpensInOneFrameTests {
    /// Opening by the window's open (the hover bar's, the menu's and the keyboard's way, which keeps the message's top;
    /// a click on the replies line keeps that line instead, `ThreadPanelKeepsWhatWasClickedTests`) and closing again: the first frame of each equals the settled one, and the opened
    /// message keeps its distance from the transcript's top through both.
    @Test func thePanelOpensAndClosesInOneFrame() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2, rootBody: Self.long, laterMessages: 30)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 1400, height: 900))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        try Self.scrollRoot(open, to: 200)
        _ = await open.scene.rest()
        let before = try Self.read(open)

        // Act
        let openingTurns = TurnRecorder(open)
        open.window.openThread(ThreadCardCompositionTests.root, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        _ = await open.scene.rest()
        let opened = try Self.read(open)
        openingTurns.stop()
        let closingTurns = TurnRecorder(open)
        open.window.closeThread()
        _ = await open.scene.rest()
        let closed = try Self.read(open)
        closingTurns.stop()
        await open.close()

        // Assert
        let opening = openingTurns.readings.first { $0.panelShown || abs($0.transcript.width - before.transcript.width) > 0.5 }
        let closing = closingTurns.readings.first { !$0.panelShown || abs($0.transcript.width - opened.transcript.width) > 0.5 }
        #expect(opened.panelShown && !closed.panelShown)
        #expect(opening.map { Self.same($0, opened) } == true, "first changed frame \(String(describing: opening)), settled \(opened)")
        #expect(opening?.panelRows ?? 0 >= 3, "the panel's first frame shows \(opening?.panelRows ?? 0) rows, not the root and its two replies")
        #expect(closing.map { Self.same($0, closed) } == true, "first changed frame \(String(describing: closing)), settled \(closed)")
        let moving = (openingTurns.readings + closingTurns.readings).flatMap(\.animated)
        #expect(moving.isEmpty, "animations: \(moving)")
        let tops = (openingTurns.readings + [opened] + closingTurns.readings + [closed]).map(\.messageTop)
        #expect(tops.allSatisfy { abs($0 - before.messageTop) <= 0.5 }, "the message stood \(before.messageTop) pt from the top, then \(tops)")
    }

    /// Reads the window at the end of every main run-loop turn, before the turn's drawing, as the display cycle lays the
    /// window out first; nothing waits on time.
    @MainActor
    final class TurnRecorder {
        /// One reading per turn, in order.
        private(set) var readings: [Reading] = []
        /// The observer on the main run loop.
        private var observer: CFRunLoopObserver?

        /// Starts recording `open`'s window.
        init(_ open: OpenWindow) {
            let made = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    open.window.window?.layoutIfNeeded()
                    if let reading = try? ThreadPanelOpensInOneFrameTests.read(open) {
                        self?.readings.append(reading)
                    }
                }
            }
            observer = made
            CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        }

        /// Stops recording.
        func stop() {
            if let observer {
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            }
            observer = nil
        }
    }

    /// Scrolls the conversation so the root's top stands `offset` below the transcript's visible top, or as near as the
    /// conversation's start allows, away from its newest message, as a reader leaves a conversation longer than its pane.
    static func scrollRoot(_ open: OpenWindow, to offset: CGFloat) throws {
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(ThreadCardCompositionTests.root)) })
        let scroll = try #require(timeline.table.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(timeline.table.rect(ofRow: index).minY - offset, 0)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Ledger B-11: a thread whose reply the store does not hold yet (it comes through `/relations`) opens with that
    /// reply in the panel's first frame: the panel waits for the reply its root counts, within `threadRepliesWait`,
    /// rather than showing the root alone and the reply a moment later.
    @Test func aReplyFromTheServerIsInThePanelsFirstFrame() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let rootID = ThreadCardCompositionTests.root
        var root = SceneMessage.text(rootID.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000)
        root.unsigned = #"{"m.relations":{"m.thread":{"count":1,"current_user_participated":false,"latest_event":\#(Self.serverReply)}}}"#
        let open = try await OpenWindow.launch(rooms: 2, extra: [root]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{}}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let relations = "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(rootID.rawValue)"
        let card = open.window.threadCard.timeline

        // Act
        open.window.openThread(rootID, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.scene.settle { !open.scene.transport.requests(.get, relations).isEmpty }
        await open.scene.time.advance(by: .milliseconds(200))
        let shownBeforeTheReply = open.window.split.isRightCardShown
        let counted = ThreadCardController.expectedReplies(in: open.window.timeline.displayed.first { $0.id == .item(.event(rootID)) })
        open.scene.transport.answer(.get, relations, status: 200, body: #"{"chunk":[\#(Self.serverReply)]}"#)
        var firstRows: [String]?
        await open.scene.settle {
            if firstRows == nil, open.window.split.isRightCardShown {
                firstRows = card.displayed.map { "\($0.id)" }
            }
            return firstRows != nil
        }
        await open.close()

        // Assert
        #expect(!shownBeforeTheReply, "the panel showed before its reply came; the root counts \(counted) replies")
        let rows = try #require(firstRows)
        #expect(rows.contains { $0.contains("$reply:fabric.test") }, "the panel's first rows: \(rows)")
    }

    /// The thread's reply as the server sends it.
    static let serverReply = #"{"event_id":"$reply:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000200000,"content":{"msgtype":"m.text","body":"reply 0","m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}}"#

    /// A long root, so the transcript's rows rewrap when it narrows.
    static let long =
        "Sharing a few field notes from our launch research before the review: the strongest signal is keeping the first week simple and visible for everyone who joins, and the second is a short written summary."

    /// What one frame shows.
    struct Reading: CustomStringConvertible {
        /// The transcript's frame in the window.
        let transcript: CGRect
        /// The panel's frame in the window, or `.zero` while it is closed.
        let panel: CGRect
        /// Whether the right card shows.
        let panelShown: Bool
        /// The rows the panel's timeline has laid out.
        let panelRows: Int
        /// The opened message's top below the transcript's visible top.
        let messageTop: CGFloat
        /// The views whose layers carry an animation.
        let animated: [String]

        /// The numbers, for a failure message.
        var description: String {
            "transcript \(transcript), panel \(panel) shown \(panelShown) rows \(panelRows), message at \(messageTop)"
        }
    }

    /// Whether two readings place every part alike, within half a point.
    static func same(_ a: Reading, _ b: Reading) -> Bool {
        func close(_ x: CGRect, _ y: CGRect) -> Bool {
            abs(x.minX - y.minX) <= 0.5 && abs(x.minY - y.minY) <= 0.5 && abs(x.width - y.width) <= 0.5 && abs(x.height - y.height) <= 0.5
        }
        return close(a.transcript, b.transcript) && close(a.panel, b.panel) && a.panelShown == b.panelShown
            && abs(a.messageTop - b.messageTop) <= 0.5
    }

    /// The root's replies bar in the transcript.
    static func repliesBar(_ open: OpenWindow) throws -> RepliesBarView {
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(ThreadCardCompositionTests.root)) })
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        return try #require(row.accessibilityChildren()?.compactMap { $0 as? RepliesBarView }.first)
    }

    /// Reads the window now, without waiting for a frame.
    static func read(_ open: OpenWindow) throws -> Reading {
        let controller = open.window
        let timeline = controller.timeline
        let table = timeline.table
        let clip = try #require(table.enclosingScrollView?.contentView)
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(ThreadCardCompositionTests.root)) })
        let top = table.rect(ofRow: index).minY - clip.bounds.minY
        let shown = controller.split.isRightCardShown
        let side = controller.sideCard.view
        let panel = shown ? side.convert(side.bounds, to: nil) : .zero
        let moving = Self.animated(in: timeline.view) + Self.animated(in: side) + Self.animated(in: controller.split.view, deep: false)
        return Reading(
            transcript: timeline.view.convert(timeline.view.bounds, to: nil), panel: panel, panelShown: shown,
            panelRows: shown ? controller.threadCard.timeline.table.numberOfRows : 0, messageTop: top, animated: moving)
    }

    /// The views at and under `view` (only `view` and its direct subviews unless `deep`) whose own layer carries an
    /// animation, with its keys. The window's running indicators elsewhere (a spinner, the typing dots) are not read.
    static func animated(in view: NSView, deep: Bool = true) -> [String] {
        let keys = view.layer?.animationKeys() ?? []
        let own = keys.isEmpty ? [] : ["\(type(of: view)) \(keys)"]
        let below = deep ? view.subviews.flatMap { animated(in: $0) } : view.subviews.flatMap { animated(in: $0, deep: false).prefix(0) + ($0.layer?.animationKeys() ?? []).map { "\(type(of: $0)) \($0)" } }
        return own + below
    }
}
