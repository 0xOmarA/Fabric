import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The rows at a window's ends (DESIGN 3.8.1): a stretch of stored events that draw nothing, longer than the window may
/// hold, between older messages and the newest ones. The window's cap is 500 stored rows here (the app's is
/// `TimelineRows.storedCap`, 10,000), the stretch 700 joins with the conversation's joins and leaves hidden, with 120
/// messages before it and 60 after. Every step runs the list's frames through `TimelineWindow.settle`.
@MainActor
@Suite(.scratchDirectory)
struct WindowEdgeRowTests {
    /// The window's cap in these tests.
    static let cap = 500

    /// Opened at the newest messages and read up to the top, the window grows through the stretch to its cap and stops:
    /// the list shows the newest 60 messages under one "Older messages" row whose button is Show Older Messages, and no
    /// "Newer messages" row, and settles.
    @Test func aStretchLongerThanTheWindowEndsInTheOlderRowAndSettles() async throws {
        // Arrange
        let (store, window, model) = try await Self.open()

        // Act
        let problems = await Self.readUpToTheOlderRow(window, model)
        let rows = window.timeline.displayed

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(rows.first?.id == .windowEdge(.older))
        #expect(!rows.contains { $0.id == .windowEdge(.newer) })
        #expect(Self.messages(in: rows) == 60)
        #expect(Self.buttonTitle(of: .windowEdge(.older), in: window) == "Show Older Messages")
        window.close()
        await store.release()
    }

    /// Show Older Messages moves the window on to the older messages; scrolling down reaches the "Newer messages" row,
    /// whose Show Newer Messages brings the newest messages back, with no "Newer messages" row at the true end. Each
    /// step settles without swapping or moving a row that stayed on screen.
    @Test func showOlderThenScrollingDownReachesTheNewerRowWhosePressReachesTheNewest() async throws {
        // Arrange
        let (store, window, model) = try await Self.open()
        var problems = await Self.readUpToTheOlderRow(window, model)

        // Act
        try Self.press(.older, in: window)
        problems += await window.settle(model).problems
        let older = window.timeline.displayed
        let nearestShown = window.visibleOffsets()[.item(.event(try EventId("$m119")))] != nil
        Self.scrollToBottom(window)
        problems += await window.settle(model).problems
        let newerShown = window.visibleOffsets()[.windowEdge(.newer)] != nil
        let newerTitle = Self.buttonTitle(of: .windowEdge(.newer), in: window)
        try Self.press(.newer, in: window)
        problems += await window.settle(model).problems
        Self.scrollToBottom(window)
        problems += await window.settle(model).problems
        let rows = window.timeline.displayed
        let oldest = TimelineRowID.item(.event(try EventId("$m0")))
        let newest = TimelineRowID.item(.event(try EventId("$m179")))

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(older.contains { $0.id == oldest })
        #expect(!older.contains { $0.id == newest })
        #expect(nearestShown, "the newest of the older messages, next to the pressed row's place, is on screen")
        #expect(newerShown)
        #expect(newerTitle == "Show Newer Messages")
        #expect(rows.last { if case .message = $0.content { true } else { false } }?.id == newest)
        #expect(!rows.contains { $0.id == .windowEdge(.newer) })
        #expect(model.reachesLiveEnd)
        window.close()
        await store.release()
    }

    /// Jump to Latest from behind the cap (after Show Older Messages) goes to the newest messages in one press: the list
    /// is at its end with no "Newer messages" row.
    @Test func jumpToLatestFromBehindTheCapShowsTheNewestWithNoNewerRow() async throws {
        // Arrange
        let (store, window, model) = try await Self.open()
        _ = await Self.readUpToTheOlderRow(window, model)
        try Self.press(.older, in: window)
        _ = await window.settle(model)

        // Act
        window.timeline.jumpToLatestRows(nil)
        let run = await window.settle(model)
        let rows = window.timeline.displayed
        let newest = TimelineRowID.item(.event(try EventId("$m179")))

        // Assert
        #expect(run.swaps.isEmpty, "\(run.swaps)")
        #expect(rows.last?.id == newest)
        #expect(!rows.contains { $0.id == .windowEdge(.newer) })
        #expect(model.reachesLiveEnd)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// A message arriving while the window is behind the cap moves nothing and changes no row: it raises the
    /// new-messages pill with one message, and the window stays where it is. The pill is judged once the window's read
    /// carries the message (`newestBeyond`): `settle` lets the query's loop hold the commit's wakeup before it asks for
    /// that read, so a loaded Mac once judged the pill before the read (1118-232249-a7ce).
    @Test func aMessageArrivingBehindTheCapRaisesThePillAndMovesNothing() async throws {
        // Arrange
        let (store, window, model) = try await Self.open()
        _ = await Self.readUpToTheOlderRow(window, model)
        try Self.press(.older, in: window)
        _ = await window.settle(model)
        let shown = window.timeline.displayed.map(\.id)
        let anchor = model.anchor

        // Act
        try await store.sync([ListsMessage("$late", in: FoldedNewestStretchTests.room, from: ListsStore.alice, body: "late", at: 1_900_000_000_000)])
        let late = TimelineRowID.item(.event(try EventId("$late")))
        await window.run { model.newestBeyond.contains { $0.id == late } }
        let run = await window.settle(model)

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(window.timeline.displayed.map(\.id) == shown)
        #expect(model.anchor == anchor)
        #expect(window.timeline.jumpPillCount == 1)
        window.close()
        await store.release()
    }

    /// A stretch longer than two windows (1,000 hidden joins between 60 older and 40 newer messages, a cap of 400):
    /// Show Older Messages pages through it twice to the older messages, and Show Newer Messages twice back to the
    /// newest. The window between draws nothing, and the list then shows its two end rows alone, never a blank list;
    /// after each press the end of the new window nearest the pressed row is on screen; nothing swaps or moves.
    @Test func showOlderAndShowNewerPageThroughAStretchLongerThanTwoWindows() async throws {
        // Arrange
        let store = try await FoldedNewestStretchTests.store(messages: 60, joins: 1_000, after: 40)
        let window = TimelineWindow(store: store)
        let model = window.model(of: FoldedNewestStretchTests.room, visibility: .joinsAndLeavesOff, storedRowCap: 400)
        window.timeline.show(model, history: window.pagination)
        var problems = await Self.readUpToTheOlderRow(window, model)
        let oldest = TimelineRowID.item(.event(try EventId("$m0")))
        let newest = TimelineRowID.item(.event(try EventId("$m99")))

        // Act
        try Self.press(.older, in: window)
        problems += await window.settle(model).problems
        let middle = window.timeline.displayed.map(\.id)
        let middleShowsNewer = window.visibleOffsets()[.windowEdge(.newer)] != nil
        try Self.press(.older, in: window)
        problems += await window.settle(model).problems
        let older = window.timeline.displayed.map(\.id)
        let nearestOlder = window.visibleOffsets()[.item(.event(try EventId("$m59")))] != nil
        Self.scrollToBottom(window)
        problems += await window.settle(model).problems
        try Self.press(.newer, in: window)
        problems += await window.settle(model).problems
        let backInTheMiddle = window.timeline.displayed.map(\.id)
        let middleShowsOlder = window.visibleOffsets()[.windowEdge(.older)] != nil
        try Self.press(.newer, in: window)
        problems += await window.settle(model).problems
        let rows = window.timeline.displayed.map(\.id)

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(middle == [.windowEdge(.older), .windowEdge(.newer)])
        #expect(middleShowsNewer)
        #expect(older.contains(oldest) && !older.contains(.windowEdge(.older)) && older.last == .windowEdge(.newer))
        #expect(nearestOlder, "the newest of the older messages, next to the pressed row's place, is on screen")
        #expect(backInTheMiddle == [.windowEdge(.older), .windowEdge(.newer)])
        #expect(middleShowsOlder)
        #expect(rows.last == newest && !rows.contains(.windowEdge(.newer)))
        #expect(model.reachesLiveEnd)
        window.close()
        await store.release()
    }

    /// The list at a window's ends rendered in light and dark for the critic, into the folder `FABRIC_DESIGN_RENDERS`
    /// names or the test's scratch folder: scrolled to the top of a window that holds its cap ("Older messages" with its
    /// button), then after Show Older Messages scrolled to the foot ("Newer messages" with its button).
    @Test func windowEndsRenderIntoTheRenderFolder() async throws {
        // Arrange
        let folder =
            if let root = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !root.isEmpty {
                URL(filePath: root, directoryHint: .isDirectory)
            } else {
                try TestScratch.newFolder(named: "window-end-renders")
            }
        let (store, window, model) = try await Self.open()
        _ = await Self.readUpToTheOlderRow(window, model)
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: .zero)
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
        _ = await window.settle(model)

        // Act
        var written = try Self.render(window, as: "window-end-older", into: folder)
        try Self.press(.older, in: window)
        _ = await window.settle(model)
        Self.scrollToBottom(window)
        _ = await window.settle(model)
        written += try Self.render(window, as: "window-end-newer", into: folder)

        // Assert
        #expect(written.count == 4)
        #expect(written.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
        window.close()
        await store.release()
    }

    /// Writes `window`'s list as `<name>.light.png` and `<name>.dark.png` in `folder`, each drawn in that appearance over
    /// the conversation pane's colour (the list draws no background of its own).
    static func render(_ window: TimelineWindow, as name: String, into folder: URL) throws -> [URL] {
        let view = try #require(window.window.contentView)
        return try [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)].map { label, appearance in
            window.window.appearance = NSAppearance(named: appearance)
            window.layout()
            view.displayIfNeeded()
            let rep = try GalleryRenderer.blankBitmap(size: view.bounds.size)
            let pane = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = pane
            try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                FabricColor.color(.cardBackground).setFill()
                NSRect(origin: .zero, size: rep.size).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = folder.appending(path: "\(name).\(label).png")
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
            return url
        }
    }

    /// A store of 120 messages, 700 joins and 60 messages, and a window over it that hides joins and leaves, holds at
    /// most `cap` stored rows, and is shown.
    static func open() async throws -> (ListsStore, TimelineWindow, TimelineModel) {
        let store = try await FoldedNewestStretchTests.store(messages: 120, joins: 700, after: 60)
        let window = TimelineWindow(store: store)
        let model = window.model(of: FoldedNewestStretchTests.room, visibility: .joinsAndLeavesOff, storedRowCap: cap)
        window.timeline.show(model, history: window.pagination)
        return (store, window, model)
    }

    /// B29's room in the window tests: the room's start a gap (its history before the person joined, unfilled), 60
    /// messages, then 450 joins and profile changes, under a cap of 400. Show Older Messages moves the window onto the
    /// messages, fewer stored rows than it may hold, under the gap: the list shows the last message before the stretch
    /// and under it "Newer messages", whose button moves the window back. Found 2026-11-18 by B29 in the real window: the
    /// window under the gap waited for a fill nobody asked for (the gap 60 messages up), so it neither grew toward the
    /// newer rows nor showed "Newer messages", and the list ended at the last message with no way down. Show Newer
    /// Messages then moves it back to the newest rows, fewer than it may hold since the live end cuts them, and scrolling
    /// up ends in "Older messages" again: read short at the live end, the window had said nothing was stored before it,
    /// so the list neither grew nor offered the row (B29 on its next run). The window grows
    /// through the stretch a page at a time, so the folded line is drawn twice with the same rows before the row comes:
    /// no row moves, and no set of rows comes back after another (`returnedSets`).
    @Test func showOlderUnderTheRoomsStartGapEndsInTheNewerRow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = FoldedNewestStretchTests.room
        try await store.join(room, name: "Folded", members: [ListsStore.alice])
        let start = FoldedNewestStretchTests.start
        try await store.syncLimited([ListsMessage("$m0", in: room, from: ListsStore.alice, body: "message 0", at: start)], prevBatch: "t-start")
        try await store.sync((1..<60).map { ListsMessage("$m\($0)", in: room, from: ListsStore.alice, body: "message \($0)", at: start + Int64($0) * 1_000) })
        try await store.sync(
            (0..<450).map { index in
                let person = try! UserId("@p\(index % 10):example.org")
                return ListsMessage(
                    "$j\(index)", in: room, from: person, type: "m.room.member",
                    content: #"{"membership":"join","displayname":"Person \#(index % 10) name \#(index)"}"#,
                    at: start + 86_400_000 + Int64(index) * 1_000, stateKey: person.rawValue)
            })
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, storedRowCap: 400)
        window.timeline.show(model, history: window.pagination)
        var problems = await Self.readUpToTheOlderRow(window, model)
        let lastMessage = TimelineRowID.item(.event(try EventId("$m59")))

        // Act
        try Self.press(.older, in: window)
        let pressed = await window.settle(model)
        Self.scrollToBottom(window)
        let bottom = await window.settle(model)
        problems += pressed.moves + bottom.moves + Self.returnedSets(pressed) + Self.returnedSets(bottom)
        let rows = window.timeline.displayed.map(\.id)
        try Self.press(.newer, in: window)
        let back = await window.settle(model)
        problems += back.moves + Self.returnedSets(back) + (await Self.readUpToTheOlderRow(window, model))
        let backRows = window.timeline.displayed.map(\.id)

        // Assert
        #expect(pressed.settled && bottom.settled && back.settled)
        #expect(problems.isEmpty, "\(problems)")
        #expect(rows.contains(lastMessage))
        #expect(rows.last == .windowEdge(.newer), "the rows end in \(rows.suffix(3))")
        #expect(backRows.first == .windowEdge(.older), "the rows start with \(backRows.prefix(3))")
        #expect(!backRows.contains(lastMessage) && !backRows.contains(.windowEdge(.newer)))
        window.close()
        await store.release()
    }

    /// Settles the list, then scrolls it to its top and settles again until the "Older messages" row shows (at most ten
    /// times), as a reader scrolling up does; the problems the settling found.
    static func readUpToTheOlderRow(_ window: TimelineWindow, _ model: TimelineModel) async -> [String] {
        var problems = await window.settle(model).problems
        for _ in 0..<10 where !window.timeline.displayed.contains(where: { $0.id == .windowEdge(.older) }) {
            let clip = window.timeline.scrollView.contentView
            clip.scroll(to: .zero)
            window.timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            problems += await window.settle(model).problems
        }
        return problems
    }

    /// A set of rows the list showed again after showing another, one sentence each: what `TimelineSettling.swaps`
    /// finds, without counting the same set drawn twice in a row (a window that grew through rows that draw nothing).
    static func returnedSets(_ run: TimelineSettling) -> [String] {
        let sets = run.updates.map(\.rows)
        return sets.indices.compactMap { index in
            sets[..<index].dropLast().contains(sets[index]) && sets[index - 1] != sets[index] ? "update \(index) showed again a set of rows shown before another" : nil
        }
    }

    /// Presses the button of the row at `edge`, as a click on it does.
    static func press(_ edge: WindowEdge, in window: TimelineWindow) throws {
        let item = try #require(window.timeline.displayed.first { $0.id == .windowEdge(edge) })
        window.timeline.perform(.loadMissing, on: item)
    }

    /// Scrolls to the last row.
    static func scrollToBottom(_ window: TimelineWindow) {
        window.timeline.scrollToLiveEdge()
        window.layout()
    }

    /// The title of the button of the row `row`, when its view is loaded.
    static func buttonTitle(of row: TimelineRowID, in window: TimelineWindow) -> String? {
        guard let index = window.timeline.displayed.firstIndex(where: { $0.id == row }) else {
            return nil
        }
        window.timeline.table.scrollRowToVisible(index)
        window.layout()
        return window.rowViews()[index]?.gapButtonTitle
    }

    /// The message rows among `rows`.
    static func messages(in rows: [TimelineItem]) -> Int {
        rows.filter { if case .message = $0.content { true } else { false } }.count
    }
}
