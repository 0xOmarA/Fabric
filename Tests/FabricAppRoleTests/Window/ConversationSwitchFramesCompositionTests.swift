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

    /// The pane as it stands now; `names` maps an event prefix (`$m0-`) to its conversation's name.
    static func frame(_ open: OpenWindow, names: [String: String]) -> PaneFrame {
        let header = open.window.header.titleButton.accessibilityLabel() ?? ""
        let rooms = Set(open.window.timeline.displayed.compactMap { item -> String? in
            guard case .item(.event(let event)) = item.id else {
                return nil
            }
            return names.first { event.rawValue.hasPrefix($0.key) }?.value
        })
        let rows = rooms.isEmpty ? "none" : rooms.sorted().joined(separator: "+")
        return PaneFrame(header: header, rows: rows, count: open.window.timeline.table.numberOfRows)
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

    /// Room 0 shown with its twenty messages; Room 1 chosen as the keyboard does: in every frame until Room 1 shows its
    /// rows, the pane shows one conversation whole, never an empty list. While the picture of the conversation shown
    /// before covers the pane, that conversation is what a frame shows.
    @Test func switchingConversationsNeverShowsAnEmptyOrMixedFrame() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 20)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let names = ["$m0-": "Room 0", "$m1-": "Room 1"]
        let window = open.window
        let session = open.session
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

        // Act
        session.open(open.rooms[1], origin: .keyboard)
        record()
        await open.scene.settle {
            record()
            return frames.last?.header == "Room 1" && frames.last?.rows == "Room 1" && !window.paneCurtainShows
        }
        let faults = frames.flatMap { frame in Self.faults(of: frame, from: "Room 0", to: "Room 1").map { "\($0) (\(frame))" } }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(frames.count) frames: \(frames)")
        #expect(frames.count == 2, "the old conversation whole, then the new one whole: \(frames)")
    }
}
