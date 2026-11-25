import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The owner's recording of 2026-11-24 ("VERY FUCKING UGLY"): he clicked "22 replies" under a long message at the foot of
/// the transcript; as the panel narrowed the transcript the message re-wrapped taller and everything moved. Motion rule 5:
/// what the person acted on stays where it was, in the first frame the panel shows and after. A click on the replies
/// line keeps that line in place (the text re-wraps above it); the hover bar, the menu and the keyboard keep the
/// message's top, a message out of view coming to a third of the way down first; closing gives every row back its place.
/// The root is tall (about seven lines at 1200 pt, ten when the panel narrows the transcript), in a 1200 x 800 window. Every reading is made in the turn the
/// panel first shows or leaves, after the one layout pass a display cycle runs before it draws.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadPanelKeepsWhatWasClickedTests {
    /// Where the root stands when its thread is opened, and by what.
    enum Opening: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// A click on the replies line of the root at the foot of the view (the conversation at its newest message).
        case repliesLineAtTheFoot
        /// A click on the replies line of the root at the top of the view.
        case repliesLineAtTheTop
        /// The hover bar's Reply in Thread (the message's top trailing corner), the root at the top of the view.
        case hoverBar
        /// The keyboard, the root scrolled out of view above.
        case keyboardOutOfView

        var testDescription: String { rawValue }
    }

    /// The replies line, or the message's top, stays where it was in the first frame the panel shows, and closing the
    /// panel gives every row on screen its place from before the opening, to the point.
    @Test(arguments: Opening.allCases)
    func whatWasClickedStaysInPlace(_ opening: Opening) async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2, rootBody: Self.tall, laterMessages: opening == .repliesLineAtTheFoot ? 0 : 30)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        switch opening {
        case .repliesLineAtTheFoot: break
        case .repliesLineAtTheTop, .hoverBar: try ThreadPanelOpensInOneFrameTests.scrollRoot(open, to: 24)
        case .keyboardOutOfView: try Self.scrollRootAway(open)
        }
        _ = await open.scene.rest()
        let before = try Self.read(open)

        // Act
        let opened = Self.TurnReader(open) { open.window.split.isRightCardShown }
        switch opening {
        case .repliesLineAtTheFoot, .repliesLineAtTheTop: try ThreadPanelOpensInOneFrameTests.repliesBar(open).onActivate()
        case .hoverBar, .keyboardOutOfView: open.window.openThread(ThreadCardCompositionTests.root, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        }
        await open.scene.settle { opened.reading != nil }
        _ = await open.scene.rest()
        let openedAtRest = try Self.read(open)
        let closed = Self.TurnReader(open) { !open.window.split.isRightCardShown }
        open.window.closeThread()
        await open.scene.settle { closed.reading != nil }
        _ = await open.scene.rest()
        let closedAtRest = try Self.read(open)
        await open.close()

        // Assert
        let first = try #require(opened.reading)
        let last = try #require(closed.reading)
        #expect(first.rootHeight > before.rootHeight + 20, "the root did not re-wrap taller: \(before.rootHeight) to \(first.rootHeight)")
        switch opening {
        case .repliesLineAtTheFoot, .repliesLineAtTheTop:
            #expect(abs(first.barTop - before.barTop) <= 0.5 && abs(openedAtRest.barTop - before.barTop) <= 0.5,
                    "the replies line stood \(before.barTop) pt down, then \(first.barTop), at rest \(openedAtRest.barTop)")
        case .hoverBar:
            #expect(abs(first.rootTop - before.rootTop) <= 0.5 && abs(openedAtRest.rootTop - before.rootTop) <= 0.5,
                    "the message's top stood \(before.rootTop) pt down, then \(first.rootTop), at rest \(openedAtRest.rootTop)")
        case .keyboardOutOfView:
            #expect(before.rootTop + before.rootHeight < 0, "the root was in view before: \(before.rootTop)")
            let third = first.rootY - min(max(first.rootY - first.visibleHeight / 3, 0), first.listHeight - first.visibleHeight)
            #expect(abs(first.rootTop - third) <= 1 && abs(openedAtRest.rootTop - first.rootTop) <= 0.5,
                    "the message's top stood \(first.rootTop) pt down in \(first.visibleHeight), expected \(third), at rest \(openedAtRest.rootTop)")
        }
        #expect(first.barSaysSeen && openedAtRest.barSaysSeen, "the replies line still says new replies while the panel shows them")
        if opening != .keyboardOutOfView {
            #expect(last.rows == before.rows && closedAtRest.rows == before.rows, "rows before \(before.rows), after closing \(last.rows), at rest \(closedAtRest.rows)")
        }
    }

    /// A root of about seven lines at 1200 pt, which re-wraps to the ten lines a body is folded to (C-413) when the panel
    /// opens: a longer body is folded to ten lines at both widths and does not grow.
    static let tall = (1...7).map { "Line \($0): the header keeps its star, the bell and the people stack, and the tabs sit under the name." }.joined(separator: " ")

    /// What one frame shows of the conversation.
    struct Reading {
        /// The root's top below the visible top.
        let rootTop: CGFloat
        /// The root's height.
        let rootHeight: CGFloat
        /// The replies line's top below the visible top.
        let barTop: CGFloat
        /// Whether the replies line says "N replies" with no new-replies mark.
        let barSaysSeen: Bool
        /// The visible height.
        let visibleHeight: CGFloat
        /// The root's top in the list.
        let rootY: CGFloat
        /// The list's height.
        let listHeight: CGFloat
        /// Every row on screen: its identity, its top below the visible top and its height, rounded to a tenth.
        let rows: [String]
    }

    /// Reads the conversation now, without waiting for a frame.
    static func read(_ open: OpenWindow) throws -> Reading {
        let timeline = open.window.timeline
        let table = timeline.table
        let clip = try #require(table.enclosingScrollView?.contentView)
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(ThreadCardCompositionTests.root)) })
        let rect = table.rect(ofRow: index)
        let row = try #require(table.rowView(atRow: index, makeIfNecessary: true))
        row.layoutSubtreeIfNeeded()
        let bar = try #require(row.accessibilityChildren()?.compactMap { $0 as? RepliesBarView }.first)
        let barTop = bar.convert(bar.bounds, to: table).minY - clip.bounds.minY
        let range = table.rows(in: clip.documentVisibleRect)
        let rows = (range.lowerBound..<range.upperBound).filter { timeline.displayed.indices.contains($0) }.map { shown in
            let frame = table.rect(ofRow: shown)
            return "\(timeline.displayed[shown].id) \(((frame.minY - clip.bounds.minY) * 10).rounded() / 10) \((frame.height * 10).rounded() / 10)"
        }
        return Reading(
            rootTop: rect.minY - clip.bounds.minY, rootHeight: rect.height, barTop: barTop, barSaysSeen: bar.unread == .read,
            visibleHeight: clip.bounds.height, rootY: rect.minY, listHeight: table.bounds.height, rows: rows)
    }

    /// Scrolls the conversation to its newest message after making sure the root lies above the visible part.
    static func scrollRootAway(_ open: OpenWindow) throws {
        let table = open.window.timeline.table
        let scroll = try #require(table.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(table.bounds.height - scroll.contentView.bounds.height, 0)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Reads the conversation at the end of the first main run-loop turn in which `condition` holds, before the turn's
    /// drawing, as the display cycle lays the window out first.
    @MainActor
    final class TurnReader {
        /// The reading of that turn.
        private(set) var reading: Reading?
        /// The observer on the main run loop.
        private var observer: CFRunLoopObserver?

        /// Starts watching `open`'s window for `condition`.
        init(_ open: OpenWindow, when condition: @escaping @MainActor () -> Bool) {
            let made = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, self.reading == nil, condition() else {
                        return
                    }
                    open.window.window?.layoutIfNeeded()
                    self.reading = try? ThreadPanelKeepsWhatWasClickedTests.read(open)
                    self.stop()
                }
            }
            observer = made
            CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        }

        /// Stops watching.
        func stop() {
            if let observer {
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            }
            observer = nil
        }
    }
}
