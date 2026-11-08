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

    /// Space tiles are Slack's workspace switcher tiles (shell/020): 32 pt at radius 8, each centred in its 52 pt pitch
    /// (tops 10 pt and 62 pt into the region), a space without a photo showing Slack's workspace initials ("Fabric
    /// Design" reads "FD") on the hue its room ID picks, and a space with a photo asking the avatar source for it at
    /// twice the tile's side and showing it once it is decoded; the chosen tile's 2 pt ring lies 2 pt outside it.
    @Test func spaceTilesAreSlacksWorkspaceTilesWithTheirPhotos() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let design = try RoomId("!design:example.org")
        let photo = try RoomId("!photo:example.org")
        try await store.joinAll([
            ListsRoom(room: design, name: "Fabric Design", kind: .space), ListsRoom(room: photo, name: "Research", kind: .space, avatar: "research"),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let avatars = RecordingRoomAvatars()
        let rail = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars, choose: { _ in })
        let window = Self.window(for: rail)

        // Act
        await frames.run { rail.displayed.count == 2 && scheduler.state == .paused }
        window.layoutIfNeeded()
        let tiles = Dictionary(uniqueKeysWithValues: rail.tiles.compactMap { tile -> (RoomId, RailTileButton)? in
            guard case .space(let id) = tile.kind else { return nil }
            return (id, tile)
        })
        let designTile = try #require(tiles[design])
        let photoTile = try #require(tiles[photo])
        let beforePhoto = photoTile.spaceFace
        avatars.deliverToAll(try RoomListAvatarTests.image())
        rail.mark(design)
        designTile.layoutSubtreeIfNeeded()

        // Assert
        #expect(rail.tiles.map(\.frame.size) == [CGSize(width: 32, height: 32), CGSize(width: 32, height: 32)])
        #expect(rail.tiles.map(\.frame.minY) == [10, 62])
        #expect(rail.tiles.allSatisfy { $0.layer?.cornerRadius == 8 })
        #expect(designTile.spaceFace == .monogram(.initials("FD"), hue: MonogramPalette.hue(for: design.rawValue).name))
        #expect(beforePhoto == .monogram(.initials("R"), hue: MonogramPalette.hue(for: photo.rawValue).name))
        #expect(avatars.asked.count == 1 && photoTile.spaceFace == .photo)
        #expect(designTile.ringBounds == designTile.bounds.insetBy(dx: -4, dy: -4) && photoTile.ringBounds == nil)
        window.close()
        await store.release()
    }

    /// The space region holds whole pitches only, so no tile is ever cut at rest: from 2 pt above the first tile's
    /// pitch (the first tile 12 pt under the hairline) down to at most 12 pt above the +; a scroll that ends mid-tile
    /// settles on the nearest whole pitch, or on the end of the document when that is nearer; the fades reach the half
    /// gap between tiles, so at rest they lie over no tile.
    @Test func spaceRegionHoldsWholeTilesAndSettlesOnThem() {
        // Arrange
        let hairlineTop: CGFloat = 242
        let createTop: CGFloat = 760

        // Act
        let region = RailSpaceLayout.region(hairlineTop: hairlineTop, createTop: createTop)
        let settled = [CGFloat(20), 30, 52, 70, 500].map { RailSpaceLayout.settled(offset: $0, maximum: 480) }

        // Assert
        #expect(region.lowerBound == hairlineTop + 12 - 10)
        #expect((region.upperBound - region.lowerBound).truncatingRemainder(dividingBy: 52) == 0)
        #expect(region.upperBound <= createTop - 12 && region.upperBound + 52 > createTop - 12)
        #expect(region.lowerBound + RailSpaceLayout.tileTop(at: 0) == hairlineTop + 12)
        #expect(settled == [0, 52, 52, 52, 480])
        #expect(RailSpaceLayout.fadeReach == 10)
    }

    /// Slack's workspace initials name a space tile: the first letter or digit of the name's first two words, uppercased;
    /// a single word gives one letter; an emoji the name starts with stands alone; a name with neither falls back to C28's
    /// room rule.
    @Test func spaceTileInitialsFollowSlacksWorkspaceInitials() {
        // Arrange
        let locale = Locale(identifier: "en_US_POSIX")
        let names = ["Fabric Design", "research", "Space 4", "🚀 Launch", "Big Fabric Team", "!!"]

        // Act
        let faces = names.map { SpaceTileInitials.face(name: $0, roomID: "!xyz:example.org", locale: locale) }

        // Assert
        #expect(faces == [.initials("FD"), .initials("R"), .initials("S4"), .emoji("🚀"), .initials("BF"), .initials("X")])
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
