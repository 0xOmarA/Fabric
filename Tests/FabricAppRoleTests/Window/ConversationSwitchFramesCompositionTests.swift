import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// An open immediately changes the conversation header. The transcript may briefly have no messages while the local
/// read finishes, but all visible rows belong to the room named in the header.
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
        let header = open.window.header.accessibilityValue() as? String ?? ""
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
    /// of two conversations.
    static func faults(of frame: PaneFrame, from: String, to: String) -> [String] {
        var found: [String] = []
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

    /// The frames from choosing the room to the first view of its messages.
    static func switchFrames(_ open: OpenWindow, to room: RoomId, named name: String, names: [String: String]) async -> [PaneFrame] {
        let window = open.window
        var frames: [PaneFrame] = []
        let record = {
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let now = Self.frame(open, names: names)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        open.session.open(room, origin: .keyboard)
        record()
        #expect(!window.paneCurtainShows)
        #expect(frames.last?.header == name)
        await open.scene.settle {
            record()
            return frames.last?.header == name && frames.last?.rows == name && !window.paneCurtainShows
        }
        return frames
    }

    /// A keyboard open updates the header immediately and shows only the selected room's messages.
    @Test func switchingConversationsShowsTheNewHeaderBeforeAnyNewRows() async throws {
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
        #expect(frames.last?.rows == "Room 1")
    }

    /// The first cached messages can be preceded by hundreds of events that fold into one line. Opening and returning
    /// both eventually draw the messages while keeping the destination's header.
    @Test func aConversationWhoseNewestStretchFoldsReachesItsMessages() async throws {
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
        #expect(first.last?.rows == "Room 1")
        #expect(again.last?.rows == "Room 1")
    }
}
