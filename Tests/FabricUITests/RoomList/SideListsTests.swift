import AppKit
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The spaces rail, the member list, the search results and the room rows' accessibility, over a real account store
/// (ES 1.8.2, 1.8.9, 1.8.11).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SideListsTests {
    /// A window around `controller`, never shown on screen.
    static func window(for controller: NSViewController, size: NSSize = NSSize(width: 320, height: 500)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(size)
        window.layoutIfNeeded()
        return window
    }

    /// The rail's space region shows the joined top-level spaces only (a subspace and a plain room are not tiles; Home
    /// is the rail's tab, not a tile), one tile each; clicking a tile chooses that space as the list's scope, and
    /// clicking the chosen tile again shows every conversation (DESIGN.md 3.5.1).
    @Test func spacesRegionShowsTopLevelSpacesAndTheChosenTileTogglesTheScope() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let work = try RoomId("!work:example.org")
        let team = try RoomId("!team:example.org")
        let play = try RoomId("!play:example.org")
        let lounge = try RoomId("!lounge:example.org")
        try await store.joinAll([
            ListsRoom(room: work, name: "Work", kind: .space, children: [team]), ListsRoom(room: team, name: "Team", kind: .space),
            ListsRoom(room: play, name: "Play", kind: .space), ListsRoom(room: lounge, name: "Lounge"),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        var chosen: [RoomListFilter] = []
        let rail = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), choose: { chosen.append($0) })
        let window = Self.window(for: rail)

        // Act
        await frames.run { rail.displayed.count == 2 && scheduler.state == .paused }
        window.layoutIfNeeded()
        let titles = rail.displayed.indices.compactMap { rail.title(at: $0) }
        let tiles = rail.tiles.count
        rail.click(work)
        let ringedAfterChoosing = rail.tiles.filter(\.isChosen).count
        rail.click(work)

        // Assert
        #expect(Set(rail.displayed.map(\.id)) == [work, play])
        #expect(Set(titles) == ["Work", "Play"])
        #expect(tiles == 2)
        #expect(ringedAfterChoosing == 1)
        #expect(rail.tiles.allSatisfy { !$0.isChosen })
        #expect(chosen == [.space(work), .all])
        window.close()
        await store.release()
    }

    /// A room whose members arrived lazily shows its known members under "Loading all members…", never as the room's
    /// whole member list; a fully loaded room shows no such line.
    @Test func lazilyLoadedMemberListIsLabelledPartial() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let lazy = try RoomId("!lazy:example.org")
        let full = try RoomId("!full:example.org")
        try await store.joinAll([
            ListsRoom(room: lazy, name: "Lazy", members: [ListsStore.alice], memberLoading: .lazy),
            ListsRoom(room: full, name: "Full", members: [ListsStore.alice, ListsStore.bob]),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let lazyList = MemberListViewController(scheduler: scheduler)
        let fullList = MemberListViewController(scheduler: scheduler)
        let lazyWindow = Self.window(for: lazyList)
        let fullWindow = Self.window(for: fullList)

        // Act
        lazyList.show(MemberListModel(room: lazy, reader: store.readers, feed: store.feed, scheduler: scheduler, loading: IgnoredMemberLoading()))
        fullList.show(MemberListModel(room: full, reader: store.readers, feed: store.feed, scheduler: scheduler, loading: IgnoredMemberLoading()))
        await frames.run { !lazyList.displayed.isEmpty && fullList.displayed.count == 3 && scheduler.state == .paused }

        // Assert
        #expect(lazyList.statusText == "Loading all members…")
        #expect(fullList.statusText == nil)
        #expect(Set(fullList.displayed.map(\.id)) == [ListsStore.me, ListsStore.alice, ListsStore.bob])
        #expect(lazyList.table.numberOfRows == lazyList.displayed.count)
        lazyWindow.close()
        fullWindow.close()
        await store.release()
    }

    /// Searching the account shows the newest query's hits, newest message first, labelled with their room's
    /// coverage; opening a hit navigates to its event.
    @Test func searchResultsShowNewestHitsWithCoverageAndOpenTheEvent() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!find:example.org")
        try await store.join(room, name: "Find", members: [ListsStore.alice])
        try await store.syncLimited(
            [
                ListsMessage("$old", in: room, body: "budget plan", at: 1_700_000_100_000),
                ListsMessage("$new", in: room, body: "budget review", at: 1_700_000_200_000),
            ], prevBatch: "earlier")
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        var opened: [Destination] = []
        let results = SearchResultsViewController(account: ListsStore.account, scheduler: scheduler, open: { opened.append($0) })
        let window = Self.window(for: results)
        let search = SearchModel(session: SearchSession(readers: store.readers, damage: ListsIgnoredDamage()), server: .localOnly)
        results.show(search)

        // Act
        search.query("budget", scope: .account)
        await frames.run { results.displayed.count == 2 && scheduler.state == .paused }
        results.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        // Assert
        #expect(results.displayed.map(\.hit.event) == [try EventId("$new"), try EventId("$old")])
        #expect(results.displayed.allSatisfy { $0.coverage == .partialHistory })
        #expect(results.statusText == nil)
        #expect(opened == [.event(ListsStore.account, room, try EventId("$new"), .main)])
        window.close()
        await store.release()
    }

    /// The room list's rows pass the audit: each reads its name, its unread count and its preview, and the list
    /// offers the "Update list" action.
    @Test func roomRowsReadNameCountsAndPreview() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!audit:example.org")
        try await store.join(room, name: "Audited", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$hi", in: room, body: "hi there", at: 1_700_000_100_000)])
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms == [room] && window.scheduler.state == .paused }

        // Act
        let report = AccessibilityAudit.audit(window.window.contentView)
        let row = report.elements.first { $0.element is RoomListRowView }
        let listActions = window.list.table.accessibilityCustomActions()?.map(\.name) ?? []

        // Assert
        #expect(report.findings.isEmpty)
        #expect(row?.role == .row)
        #expect(row.map { SideListsTests.withoutIsolation($0.label) } == "Audited, 1 unread, hi there")
        #expect(listActions == ["Update list"])
        window.close()
        await store.release()
    }

    /// `text` without bidirectional isolation marks.
    static func withoutIsolation(_ text: String) -> String {
        text.replacing("\u{2068}", with: "").replacing("\u{2069}", with: "")
    }
}

/// Search damage reports, ignored.
struct ListsIgnoredDamage: SearchDamageSink {
    /// Ignored.
    func damaged(_ target: SearchRebuildTarget) async {}
}

/// A member list's whole-list requests, ignored: these tests read what the store holds.
struct IgnoredMemberLoading: MemberListLoading {
    /// Does nothing.
    func loadAllMembers(of room: RoomId) async {}
}
