import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The window as the person comes back to it, frame by frame (the owner's report of 2026-11-18, "the app seems to be
/// full of these flickers"): when the window takes the account over from the background part that held it, and when the
/// Mac wakes from sleep and the sync brings what arrived meanwhile, the list and the conversation keep their rows in
/// every frame, never an empty pane, and every message row on screen keeps its view.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReturnFramesCompositionTests {
    /// What the window shows now: its list's rows and its conversation's rows.
    static func frame(of window: MainWindowController) -> String {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let list = window.session.map { "list \($0.list.table.numberOfRows)" } ?? "no list"
        let conversation = window.timeline.view.isHiddenOrHasHiddenAncestor ? "no conversation" : "conversation \(window.timeline.table.numberOfRows)"
        return "\(list), \(conversation)"
    }

    /// The message rows of the conversation that have a view, with the view.
    static func views(of window: MainWindowController) -> [TimelineRowID: ObjectIdentifier] {
        var views: [TimelineRowID: ObjectIdentifier] = [:]
        window.timeline.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? TimelineRowView, let id = row.item?.id else {
                return
            }
            views[id] = ObjectIdentifier(row)
        }
        return views
    }

    /// What is wrong with `frames`: a frame whose list or conversation shows no row.
    static func faults(of frames: [String]) -> [String] {
        frames.filter { $0.contains("list 0") || $0.hasSuffix("conversation 0") }
    }

    /// The window opened while the background part holds the account, a conversation shown with its rows; the holder
    /// lets go and the window's process takes the account over: no frame empties a pane, and every message row keeps its
    /// view.
    @Test func takingTheAccountOverFromTheBackgroundKeepsEveryRow() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 3, messages: 20)
        let open = bench.open
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let coordinator = try #require(open.composition.process?.runtime.coordinator)
        let account = open.account.key
        let views = Self.views(of: window)
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        bench.releaseHolder()
        record()
        await open.scene.settle(untilAsync: {
            record()
            return await coordinator.runtime(of: account) != nil
        })
        _ = await open.scene.rest()
        record()
        let after = Self.views(of: window)
        let remade = views.keys.filter { after[$0] != nil && after[$0] != views[$0] }
        await bench.close()

        // Assert
        #expect(Self.faults(of: frames).isEmpty, "\(frames)")
        #expect(remade.isEmpty, "\(remade.count) rows remade: \(remade.prefix(4))")
    }

    /// A conversation shown with its rows; the Mac sleeps and wakes, and the sync after the wake brings three messages
    /// from Alice: no frame empties a pane, and every message row on screen before keeps its view.
    @Test func aSleepAndAWakeKeepEveryRow() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await OpenWindow.launch(rooms: 3, messages: 20, systemEvents: events)
        await open.waitUntilOwned()
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let views = Self.views(of: window)
        let last = TimelineRowID.item(.event(try EventId("$after2:fabric.test")))
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        events.post(.willSleep)
        await open.scene.settle {
            record()
            return true
        }
        let messages = (0..<3).map { index in
            #"{"event_id":"$after\#(index):fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(1_700_000_900_000 + index * 1_000),"content":{"msgtype":"m.text","body":"after the wake \#(index)"}}"#
        }
        open.scene.transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-after-wake","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(messages.joined(separator: ","))],"limited":false}}}}}"#)
        events.post(.didWake)
        await open.scene.settle {
            record()
            return window.timeline.displayed.contains { $0.id == last }
        }
        _ = await open.scene.rest()
        record()
        let after = Self.views(of: window)
        let remade = views.keys.filter { after[$0] != nil && after[$0] != views[$0] }
        await open.close()

        // Assert
        #expect(Self.faults(of: frames).isEmpty, "\(frames)")
        #expect(remade.isEmpty, "\(remade.count) rows remade: \(remade.prefix(4))")
    }
}
