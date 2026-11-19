import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The header's tabs, frame by frame (the owner's report of 2026-11-18, "the app seems to be full of these flickers"):
/// from Messages to a tab that has something to list and back, every frame shows the messages with their rows or the
/// tab with its rows, never a tab with nothing in it while its rows are read, never nothing; and back on Messages every
/// message row on screen keeps its view, unconfigured.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeaderTabFramesCompositionTests {
    /// A tab walked, with what it lists.
    enum Walked: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case threads
        case pins
        case files

        var testDescription: String { rawValue }

        /// The tab's label.
        var label: String {
            switch self {
            case .threads: L10n.headerTabThreads()
            case .pins: L10n.headerTabPins()
            case .files: L10n.headerTabFiles()
            }
        }

        /// A window over a room this tab lists something of, the room shown with its rows.
        func launch() async throws -> OpenWindow {
            switch self {
            case .threads:
                let open = try await ThreadCardCompositionTests.launch(laterMessages: 6)
                try await open.showRoomWithRows(open.rooms[0])
                return open
            case .pins:
                return try await PinsTabCompositionTests.launch(
                    state: [PinsTabCompositionTests.moderator, PinsTabCompositionTests.pins(#"["$c:fabric.test","$a:fabric.test","$b:fabric.test"]"#)])
            case .files:
                let open = try await OpenWindow.launch(rooms: 1, extra: FilesTabCompositionTests.media)
                try await open.showRoomWithRows(open.rooms[0])
                return open
            }
        }

        /// The rows the tab shows now, nil while it is not shown.
        @MainActor
        func rows(in window: MainWindowController) -> Int? {
            switch self {
            case .threads: window.threadsTab.map { $0.view.isHiddenOrHasHiddenAncestor ? nil : $0.displayed.count } ?? nil
            case .pins: window.pinsTab.map { $0.view.isHiddenOrHasHiddenAncestor ? nil : $0.shownCards.count } ?? nil
            case .files: window.filesTab.map { $0.view.isHiddenOrHasHiddenAncestor ? nil : $0.shownEntries.count } ?? nil
            }
        }
    }

    /// The message rows of `timeline` that have a view, with the view and how many times it was configured.
    static func messageViews(of timeline: TimelineViewController) -> [TimelineRowID: (ObjectIdentifier, Int)] {
        var views: [TimelineRowID: (ObjectIdentifier, Int)] = [:]
        timeline.table.enumerateAvailableRowViews { view, row in
            guard let row = view as? TimelineRowView, let id = row.item?.id else {
                return
            }
            views[id] = (ObjectIdentifier(row), row.configurationCount)
        }
        return views
    }

    /// Messages, then `walked`'s tab until it lists its rows, then Messages again: two changes of what shows and no
    /// frame in between, and every message row view kept, unconfigured.
    @Test(arguments: Walked.allCases)
    func aTabAndBackShowNoEmptyFrameAndRedrawNoMessage(_ walked: Walked) async throws {
        // Arrange
        let open = try await walked.launch()
        await open.waitUntilOwned()
        let window = open.window
        var frames: [String] = []
        let record = {
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let now: String
            if let rows = walked.rows(in: window) {
                now = "\(walked.rawValue) with \(rows) rows"
            } else if !window.timeline.view.isHiddenOrHasHiddenAncestor {
                now = "messages with \(window.timeline.table.numberOfRows) rows"
            } else {
                now = "nothing"
            }
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        let views = Self.messageViews(of: window.timeline)

        // Act
        try PinsTabCompositionTests.press(walked.label, in: window)
        record()
        await open.scene.settle {
            record()
            return (walked.rows(in: window) ?? 0) > 0
        }
        try PinsTabCompositionTests.press(L10n.headerTabMessages(), in: window)
        record()
        await open.scene.settle {
            record()
            return window.pane.tabContent == nil
        }
        let after = Self.messageViews(of: window.timeline)
        let redrawn = views.compactMap { id, view -> String? in
            guard let now = after[id] else {
                return nil
            }
            return now.0 != view.0 ? "\(id) got another view" : now.1 != view.1 ? "\(id) was configured again" : nil
        }
        await open.close()

        // Assert
        #expect(frames.count == 3, "messages, the tab with its rows, messages: \(frames)")
        #expect(!frames.contains { $0.hasSuffix(" 0 rows") || $0 == "nothing" }, "\(frames)")
        #expect(redrawn.isEmpty, "\(redrawn.prefix(4))")
    }
}
