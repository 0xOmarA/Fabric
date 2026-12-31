import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The dates when the conversation changes (the owner's report of 2026-11-24, "look at how the dates just jump around
/// when I go from one channel to another"; DECISIONS "Motion"): the list's selected row and the conversation the pane
/// shows match whenever it draws messages. In the first frame with the new conversation's rows every date marker, the pinned
/// one included, is at its final place with its final opacity and words, and nothing about them changes in the half
/// second after; no two date markers share a line. Measured in the owner's recording before: the list's row took its
/// selected look 85 to 125 ms before the transcript changed, and the pinned date faded in over 150 to 250 ms after it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationSwitchDatesCompositionTests {
    /// One date marker as drawn: its words, its frame in the window and whether it is fading or moving.
    struct Marker: Equatable, CustomStringConvertible {
        let label: String
        let frame: CGRect
        let alpha: CGFloat
        let animating: Bool

        var description: String { "\(label) at \(frame.origin.y.rounded()) alpha \(alpha)\(animating ? " animating" : "")" }
    }

    /// One frame: the conversation the list draws selected, the conversation the pane shows, and its date markers.
    struct Frame: Equatable, CustomStringConvertible {
        let selected: [String]
        let shown: String
        let markers: [Marker]

        var description: String { "selected \(selected), shows \(shown), markers \(markers)" }
    }

    /// Room 0's earlier days: twelve messages on each of the two days before the scene's day, so its list holds three
    /// day dividers and its newest screen pins the day before; Room 1 has the scene's day alone.
    static func earlierDays(in room: RoomId) -> [SceneMessage] {
        (1...2).flatMap { daysBefore in
            (0..<12).map { index in
                SceneMessage.text(
                    "$m0-d\(daysBefore)-\(index):fabric.test", in: room, body: "earlier message \(daysBefore)-\(index)",
                    at: 1_700_000_100_000 - Int64(daysBefore) * 86_400_000 + Int64(index) * 60_000)
            }
        }
    }

    @Test func theDayStaysClearOfTheWritingAndOfNewArrivals() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 45)
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        try await open.showRoomWithRows(open.rooms[0])
        window.layoutIfNeeded()
        let header = open.window.header
        let day = open.window.timeline.stickyDate
        let button = try #require(day.menuButton)
        let before = button.convert(button.bounds, to: header)
        #expect(header.bounds.contains(before))
        #expect(!header.tabs.contains { !$0.isHidden && $0.frame.intersects(before) })
        header.offerLatest(onEarlierPage: false, newMessages: 1)
        window.layoutIfNeeded()
        #expect(day.menuButton === button && button.convert(button.bounds, to: header) == before)
        let middle = CGPoint(x: before.midX, y: before.midY)
        #expect(window.contentView?.hitTest(header.convert(middle, to: nil)) === button)
        await open.close()
    }

    /// The selected room, its visible rows and the date markers currently drawn.
    static func frame(_ open: OpenWindow) -> Frame {
        let window = open.window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        var selected: [String] = []
        open.session.list.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? RoomListRowView, row.showsSelection, let item = row.item {
                selected.append(open.rooms.firstIndex(of: item.id).map { "Room \($0)" } ?? item.id.rawValue)
            }
        }
        let timeline = window.timeline
        let table = timeline.table
        let visible = table.rows(in: table.visibleRect)
        let drawn = timeline.displayed.enumerated().filter { visible.contains($0.offset) }.map(\.element)
        let rooms = Set(drawn.compactMap { item -> String? in
            guard case .item(.event(let event)) = item.id else {
                return nil
            }
            return event.rawValue.hasPrefix("$m0-") ? "Room 0" : event.rawValue.hasPrefix("$m1-") ? "Room 1" : nil
        })
        let shown = rooms.isEmpty ? "none" : rooms.sorted().joined(separator: "+")
        var markers: [Marker] = []
        let sticky = timeline.stickyDate
        if !sticky.isHidden, let pill = sticky.presentation.pill {
            markers.append(Self.marker(pill, in: sticky))
        }
        for index in visible.location..<NSMaxRange(visible) {
            guard let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, !row.isHidden,
                let pill = row.subviews.compactMap({ $0 as? DatePillView }).first, !pill.isHidden, let layout = pill.presentation.pill
            else {
                continue
            }
            let marker = Self.marker(layout, in: pill)
            let clip = timeline.scrollView.contentView
            if clip.convert(clip.bounds, to: nil).intersects(marker.frame) {
                markers.append(marker)
            }
        }
        return Frame(selected: selected.sorted(), shown: shown, markers: markers.sorted { $0.frame.minY < $1.frame.minY })
    }

    /// A drawn pill as a marker: its frame in the window, its view's opacity, and whether a layer animation runs on it.
    static func marker(_ layout: DatePillLayout, in view: DatePillView) -> Marker {
        let animating = !(view.layer?.animationKeys() ?? []).isEmpty
        return Marker(label: layout.label, frame: view.convert(layout.frame, to: nil), alpha: view.alphaValue, animating: animating)
    }

    /// Room 0 shown with its three days; Room 1 chosen as a person chooses it: in every frame the list's selected row is
    /// the conversation the pane shows; in the first frame with Room 1's rows no marker fades or moves, and the frames of
    /// the next half second show the same markers; no two markers share a line in any frame. Then back to Room 0, the
    /// same.
    @Test func theSelectionAndTheDatesChangeTogetherAndStay() async throws {
        let earlier = Self.earlierDays(in: try RoomId("!room0:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 2, messages: 20, extra: earlier)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])

        let there = await Self.switchFrames(open, to: open.rooms[1], named: "Room 1")
        let back = await Self.switchFrames(open, to: open.rooms[0], named: "Room 0")
        await open.close()

        for (name, frames) in [("to Room 1", there), ("back to Room 0", back)] {
            let faults = Self.faults(of: frames)
            #expect(faults.isEmpty, "\(name): \(faults); frames \(frames)")
        }
    }

    /// The frames from choosing the room until half a second after its messages show.
    static func switchFrames(_ open: OpenWindow, to room: RoomId, named name: String) async -> [Frame] {
        var frames: [Frame] = []
        let record = {
            let now = Self.frame(open)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        open.session.open(room, origin: .pointer)
        record()
        #expect(frames.last?.selected == [name])
        await open.scene.settle {
            record()
            return frames.last?.shown == name && !open.window.paneCurtainShows
        }
        // Half a second after, on the scene's own clock, in steps of a frame or three.
        for _ in 0..<10 {
            await open.scene.time.advance(by: .milliseconds(50))
            record()
        }
        return frames
    }

    /// What is wrong with a switch's frames: a frame whose selected row is not the conversation shown, two markers on one
    /// line, a marker fading or moving, or any change of the markers after the first frame with the new rows.
    static func faults(of frames: [Frame]) -> [String] {
        var found: [String] = []
        for frame in frames {
            if frame.shown != "none", frame.selected != [frame.shown] {
                found.append("the list selects \(frame.selected) while the pane shows \(frame.shown)")
            }
            for (a, b) in zip(frame.markers, frame.markers.dropFirst()) where a.frame.maxY > b.frame.minY + 0.5 {
                found.append("two markers on one line: \(a) and \(b)")
            }
            for marker in frame.markers where marker.animating || marker.alpha < 1 {
                found.append("a marker not at rest: \(marker)")
            }
        }
        guard let last = frames.last, let first = frames.firstIndex(where: { $0.shown == last.shown && $0.shown != frames.first?.shown }) else {
            return found + ["the new conversation never showed"]
        }
        for frame in frames[first...] where frame.markers != last.markers {
            found.append("the markers changed after the new rows showed: \(frame.markers) then \(last.markers)")
        }
        return found
    }
}
