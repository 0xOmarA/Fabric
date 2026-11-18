import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Switching conversations, frame by frame (the owner's report of 2026-11-18, "the app seems to be full of these
/// flickers"): from the moment the switch is asked for until the new conversation shows its rows, every frame either
/// still shows the old conversation whole (its header over its rows) or the new one whole; never the new header over the
/// old conversation's rows, and never a conversation pane with no row while the conversation has messages. Measured
/// before the fix: four frames, the old header over an empty list, then the new header over an empty list, between
/// the two conversations. A frame under the picture the window lays over the pane while it switches
/// (`MainWindowController.paneCurtainShows`) shows the conversation the picture was taken of.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationSwitchFramesCompositionTests {
    /// One frame of the conversation pane: the conversation the header names, the conversation whose rows the list shows
    /// (by their events' prefix), and how many rows the list has.
    struct PaneFrame: Equatable, CustomStringConvertible {
        let header: String
        let rows: String
        let count: Int

        var description: String { "header \(header), rows of \(rows), \(count) rows" }
    }

    /// The pane as it stands now, from the rows the list draws in its visible part, as the gate's rows read them;
    /// `names` maps an event prefix (`$m0-`) to its conversation's name.
    static func frame(_ open: OpenWindow, names: [String: String]) -> PaneFrame {
        let header = open.window.header.titleButton.accessibilityLabel() ?? ""
        let table = open.window.timeline.table
        let visible = table.rows(in: table.visibleRect)
        let drawn = open.window.timeline.displayed.enumerated().filter { visible.contains($0.offset) }.map(\.element)
        let rooms = Set(drawn.compactMap { item -> String? in
            guard case .item(.event(let event)) = item.id else {
                return nil
            }
            return names.first { event.rawValue.hasPrefix($0.key) }?.value
        })
        let rows = rooms.isEmpty ? "none" : rooms.sorted().joined(separator: "+")
        return PaneFrame(header: header, rows: rows, count: drawn.count)
    }

    /// What is wrong with `frame` of a switch to `to` from `from`: the new header over another conversation's rows, rows
    /// of two conversations, or no row at all.
    static func faults(of frame: PaneFrame, from: String, to: String) -> [String] {
        var found: [String] = []
        if frame.count == 0 || frame.rows == "none" {
            found.append("an empty frame")
        }
        if frame.rows.contains("+") {
            found.append("rows of two conversations")
        }
        if frame.header == to, frame.rows != to, frame.rows != "none" {
            found.append("\(to)'s header over \(frame.rows)'s rows")
        }
        if frame.header == from, frame.rows == to {
            found.append("\(from)'s header over \(to)'s rows")
        }
        return found
    }

    /// The frames of the pane from choosing `room` as the keyboard does until `name` shows whole and the picture of the
    /// conversation shown before is gone; a frame under the picture shows the conversation the picture was taken of.
    static func switchFrames(_ open: OpenWindow, to room: RoomId, named name: String, names: [String: String]) async -> [PaneFrame] {
        let window = open.window
        var frames: [PaneFrame] = []
        var uncovered: PaneFrame?
        let record = {
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let drawn = Self.frame(open, names: names)
            let now = window.paneCurtainShows ? uncovered ?? drawn : drawn
            if !window.paneCurtainShows {
                uncovered = drawn
            }
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        open.session.open(room, origin: .keyboard)
        record()
        await open.scene.settle {
            record()
            return frames.last?.header == name && frames.last?.rows == name && !window.paneCurtainShows
        }
        return frames
    }

    /// Room 0 shown with its twenty messages; Room 1 chosen as the keyboard does: in every frame until Room 1 shows its
    /// rows, the pane shows one conversation whole, never an empty list. While the picture of the conversation shown
    /// before covers the pane, that conversation is what a frame shows.
    @Test func switchingConversationsNeverShowsAnEmptyOrMixedFrame() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 20)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let names = ["$m0-": "Room 0", "$m1-": "Room 1"]

        // Act
        let frames = await Self.switchFrames(open, to: open.rooms[1], named: "Room 1", names: names)
        let faults = frames.flatMap { frame in Self.faults(of: frame, from: "Room 0", to: "Room 1").map { "\($0) (\(frame))" } }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(frames.count) frames: \(frames)")
        #expect(frames.count == 2, "the old conversation whole, then the new one whole: \(frames)")
    }

    /// Room 1 holds twenty messages, then 450 joins and name changes of ten people, which fold to one line (rows B29 and
    /// B41: a first window of such a conversation draws its folded line alone, and the gate of 2026-11-18 saw a
    /// conversation opened again draw none of its messages for two frames). Opened from Room 0 for the first time, then
    /// again after Room 0: until it shows whole, the pane shows Room 0 whole, never Room 1's folded line alone or no row.
    @Test func aConversationWhoseNewestStretchFoldsShowsWholeOpenedFirstAndAgain() async throws {
        // Arrange
        let room = try RoomId("!room1:fabric.test")
        let people = (0..<10).map { "@person\($0):fabric.test" }
        let folded = try (0..<450).map { index in
            let person = people[index % people.count]
            let content = index < people.count ? #"{"membership":"join"}"# : #"{"membership":"join","displayname":"Person \#(index % people.count) name \#(index)"}"#
            return SceneMessage(
                room: room, id: "$fold\(index):fabric.test", type: "m.room.member", content: content, timestamp: 1_700_000_200_000 + Int64(index) * 1_000,
                sender: try UserId(person), stateKey: person)
        }
        let open = try await OpenWindow.launch(rooms: 2, messages: 20, extra: folded)
        await open.waitUntilOwned()
        let names = ["$m0-": "Room 0", "$m1-": "Room 1"]
        try await open.showRoomWithRows(open.rooms[0])

        // Act
        let first = await Self.switchFrames(open, to: open.rooms[1], named: "Room 1", names: names)
        _ = await Self.switchFrames(open, to: open.rooms[0], named: "Room 0", names: names)
        let again = await Self.switchFrames(open, to: open.rooms[1], named: "Room 1", names: names)
        let faults = (first + again).flatMap { frame in Self.faults(of: frame, from: "Room 0", to: "Room 1").map { "\($0) (\(frame))" } }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "first \(first), again \(again)")
        #expect(first.count == 2, "Room 0 whole, then Room 1 whole: \(first)")
        #expect(again.count == 2, "Room 0 whole, then Room 1 whole: \(again)")
    }
}
