import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The sidebar's first load (DESIGN 3.3: the eight delayed skeleton rows): while the account's first sync is pending the
/// list draws them once the loading delay has passed, and takes them away when the stream is live.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarFirstLoadRowsTests {
    /// Mistake: a first load drawn as an empty list (C-13: nothing tested that the delayed rows ever show; with them
    /// switched off every list test passed): none at once, the eight rows once the delay passed, none after the first
    /// conversation arrived and the stream is live.
    @Test func aPendingFirstLoadShowsTheDelayedRowsThenTakesThemAway() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let window = RoomListWindow(store: store)
        defer { window.close() }
        await window.run { window.scheduler.state == .paused }
        let atOnce = Self.loadingRows(in: window)

        // Act
        await window.time.advance(by: .seconds(1))
        await Self.turns(of: window) { Self.loadingRows(in: window)?.showsRows == true }
        let delayed = Self.loadingRows(in: window)?.showsRows
        let room = try RoomId("!first:example.org")
        try await store.joinAll([ListsRoom(room: room, name: "First", members: [ListsStore.alice])])
        try await store.sync([ListsMessage("$first", in: room, body: "hello", at: 1_700_000_100_000)])
        window.board.report(.answering(.live), for: ListsStore.account)
        var frames = 0
        await window.run {
            frames += 1
            return Self.loadingRows(in: window) == nil || frames > 200
        }
        let afterLive = Self.loadingRows(in: window)

        // Assert
        #expect(atOnce == nil)
        #expect(delayed == true)
        #expect(afterLive == nil)
        await store.release()
    }

    /// Lets the window's tasks run until `done` holds, at most 200 turns, so a list that never shows the rows (which asks
    /// for no frame) fails at once instead of waiting.
    static func turns(of window: RoomListWindow, until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            await window.run { true }
            await Task.yield()
        }
    }

    /// The loading rows in the list's view, if any.
    static func loadingRows(in window: RoomListWindow) -> SidebarLoadingRows? {
        Self.descendants(of: window.list.view).compactMap { $0 as? SidebarLoadingRows }.first
    }

    /// Every view under `root`.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
