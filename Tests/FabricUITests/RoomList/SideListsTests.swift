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
        #expect(rail.tiles.map(\.frame.size) == [CGSize(width: 36, height: 36), CGSize(width: 36, height: 36)])
        #expect(rail.tiles.map(\.frame.minY) == [8, 60])
        #expect(rail.tiles.allSatisfy { $0.layer?.cornerRadius == 8 })
        #expect(designTile.spaceFace == .initials(.initials("FD")))
        var tileFill: CGColor?
        designTile.effectiveAppearance.performAsCurrentDrawingAppearance { tileFill = FabricColor.color(.accountTile).cgColor }
        #expect(designTile.faceFill == tileFill)
        var initialsColour: NSColor?
        designTile.effectiveAppearance.performAsCurrentDrawingAppearance { initialsColour = FabricColor.color(.accountTileText) }
        #expect(designTile.drawnInitials?.text == "FD" && designTile.drawnInitials?.colour == initialsColour)
        #expect(photoTile.faceFill == nil && photoTile.drawnInitials == nil)
        #expect(beforePhoto == .initials(.initials("R")))
        #expect(avatars.asked.count == 1 && photoTile.spaceFace == .photo)
        #expect(designTile.ringBounds == designTile.bounds.insetBy(dx: -4, dy: -4) && photoTile.ringBounds == nil)
        window.close()
        await store.release()
    }

    /// A space tile's face and initials as drawn, resolved in the tile's appearance.
    static func face(of tile: RailTileButton) -> (fill: SRGBValue?, initials: SRGBValue?) {
        var initials: SRGBValue?
        tile.effectiveAppearance.performAsCurrentDrawingAppearance {
            initials = ShellIncreaseContrastTests.value(of: tile.drawnInitials?.colour?.cgColor)
        }
        return (ShellIncreaseContrastTests.value(of: tile.faceFill), initials)
    }

    /// Space tiles follow the display options of the window whose rail hosts the region (C31, 2.9.9): with Increase
    /// Contrast on when the shell's rail takes the region, the tiles the region then builds draw their faces in
    /// `accountTile`'s and their initials in `accountTileText`'s increased-contrast values; turned off while they show,
    /// the same tiles draw the standard values.
    @Test func spaceTilesFollowTheWindowsIncreaseContrast() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let design = try RoomId("!design:example.org")
        try await store.joinAll([ListsRoom(room: design, name: "Fabric Design", kind: .space)])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: .increased))
        let (shell, window) = ShellIncreaseContrastTests.shell(.dark, options: options)
        let spaces = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), choose: { _ in })

        // Act
        shell.rail.showSpaces(spaces)
        shell.rail.hasSpaces = true
        await frames.run { spaces.displayed.count == 1 && scheduler.state == .paused }
        let tile = try #require(spaces.tiles.first)
        let increased = Self.face(of: tile)
        options.set(.standard)
        let standard = Self.face(of: tile)

        // Assert
        let high = FabricUI.DesignAppearance.highContrastDark
        #expect(FabricColor.resolved(ThemeColourRole.accountTile, in: high) != FabricColor.resolved(ThemeColourRole.accountTile, in: .dark))
        #expect(ShellIncreaseContrastTests.same(increased.fill, FabricColor.resolved(ThemeColourRole.accountTile, in: high)), "\(String(describing: increased.fill))")
        #expect(
            ShellIncreaseContrastTests.same(increased.initials, FabricColor.resolved(ThemeColourRole.accountTileText, in: high)),
            "\(String(describing: increased.initials))")
        #expect(ShellIncreaseContrastTests.same(standard.fill, FabricColor.resolved(ThemeColourRole.accountTile, in: .dark)), "\(String(describing: standard.fill))")
        #expect(
            ShellIncreaseContrastTests.same(standard.initials, FabricColor.resolved(ThemeColourRole.accountTileText, in: .dark)),
            "\(String(describing: standard.initials))")
        window.close()
        await store.release()
    }

    /// The space region fills the space column in whole pitches only, so no tile is ever cut at rest: from the column's
    /// top, its first tile 8 pt down, level with the account tile, to at most 12 pt above the column's foot; a scroll
    /// that ends mid-tile settles on the nearest whole pitch, or on the end of the document when that is nearer; the
    /// fades reach the half gap between tiles, so at rest they lie over no tile.
    @Test func spaceRegionHoldsWholeTilesAndSettlesOnThem() {
        // Arrange
        let columnHeight: CGFloat = 860

        // Act
        let region = RailSpaceLayout.region(columnHeight: columnHeight)
        let settled = [CGFloat(20), 30, 52, 70, 500].map { RailSpaceLayout.settled(offset: $0, maximum: 480) }

        // Assert
        #expect(region.lowerBound == 0)
        #expect((region.upperBound - region.lowerBound).truncatingRemainder(dividingBy: 52) == 0)
        #expect(region.upperBound <= columnHeight - 12 && region.upperBound + 52 > columnHeight - 12)
        #expect(region.lowerBound + RailSpaceLayout.tileTop(at: 0) == FabricMetric[.railAccountTop])
        #expect(settled == [0, 52, 52, 52, 480])
        #expect(RailSpaceLayout.fadeReach == 8)
    }

    /// Slack's workspace initials name a space tile: the first letter or digit of the name's first two words, uppercased;
    /// a word that is a number gives its digits whole, up to two, so neighbouring "Space 10", "Space 11" and "Space 12"
    /// never read alike; a single word gives one letter; an emoji the name starts with stands alone; a name with neither
    /// falls back to C28's room rule.
    @Test func spaceTileInitialsFollowSlacksWorkspaceInitials() {
        // Arrange
        let locale = Locale(identifier: "en_US_POSIX")
        let names = ["Fabric Design", "research", "Space 4", "🚀 Launch", "Big Fabric Team", "!!", "Space 10", "Space 11", "Space 123"]

        // Act
        let faces = names.map { SpaceTileInitials.face(name: $0, roomID: "!xyz:example.org", locale: locale) }

        // Assert
        #expect(faces == [
            .initials("FD"), .initials("R"), .initials("S4"), .emoji("🚀"), .initials("BF"), .initials("X"), .initials("S10"), .initials("S11"),
            .initials("S12"),
        ])
    }

    /// The rail's Mentions count (DESIGN.md 3.5.3) never holds up the first frame: the region's first frame shows the
    /// spaces while the count is still unknown, its query not yet started; at the frames after it the count arrives,
    /// counting the rooms with a mention and leaving out the one whose alerts are hidden.
    @Test func mentionsCountArrivesAfterTheFirstFrameWithoutHoldingItUp() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let id = { (name: String) in try RoomId("!\(name):example.org") }
        let space = try id("space"), m1 = try id("m1"), m2 = try id("m2"), q1 = try id("q1"), plain = try id("plain")
        let alice = [ListsStore.alice]
        try await store.joinAll(
            [m1, m2, q1, plain].map { ListsRoom(room: $0, name: $0.rawValue, members: alice) } + [
                ListsRoom(room: space, name: "Space", kind: .space, children: [m1])
            ])
        try await store.syncGlobalAccountData(
            type: "m.push_rules", content: #"{"global":{"room":[{"rule_id":"!q1:example.org","default":false,"enabled":true,"actions":[]}]}}"#)
        let mention = #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#
        try await store.sync([
            ListsMessage("$m1", in: m1, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
            ListsMessage("$m2", in: m2, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
            ListsMessage("$q1", in: q1, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
            ListsMessage("$p1", in: plain, body: "plain"),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let rail = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), account: ListsStore.me, choose: { _ in })
        var heard: [Int?] = []
        rail.mentionedRoomsChanged = { heard.append($0) }
        let window = Self.window(for: rail)

        // Act
        await frames.run { rail.displayed.count == 1 }
        let atFirstFrame = (spaces: rail.displayed.map(\.id), count: rail.mentionedRooms, heard: heard)
        await frames.run { rail.mentionedRooms != nil && scheduler.state == .paused }
        let afterwards = rail.mentionedRooms
        window.close()
        await store.release()

        // Assert
        #expect(atFirstFrame.spaces == [space])
        #expect(atFirstFrame.count == nil && atFirstFrame.heard.isEmpty)
        #expect(afterwards == 2)
        #expect(heard == [2])
    }

    /// A space tile marks its rooms as Slack's workspace switcher marks a workspace (DESIGN.md 3.5.3, shell/020): the
    /// number of its rooms with a mention (subspaces' rooms included), else a 7 pt dot just outside its top trailing
    /// corner while one is unread with alerts on; a space whose only unread room has its alerts hidden, or with nothing
    /// unread, shows neither. A later message changes a tile's mark in place: the tiles are not built again.
    @Test func spaceTileMarksFollowTheRoomFormulas() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let id = { (name: String) in try RoomId("!\(name):example.org") }
        let mentions = try id("mentions"), dots = try id("dots"), muted = try id("muted"), quiet = try id("quiet"), inner = try id("inner")
        let m1 = try id("m1"), m2 = try id("m2"), m3 = try id("m3"), d1 = try id("d1"), q1 = try id("q1"), z1 = try id("z1")
        let alice = [ListsStore.alice]
        try await store.joinAll(
            [m1, m2, m3, d1, q1, z1].map { ListsRoom(room: $0, name: $0.rawValue, members: alice) } + [
                ListsRoom(room: mentions, name: "Mentions", kind: .space, children: [m1, m2, inner]), ListsRoom(room: inner, name: "Inner", kind: .space, children: [m3]),
                ListsRoom(room: dots, name: "Dots", kind: .space, children: [d1]), ListsRoom(room: muted, name: "Muted", kind: .space, children: [q1]),
                ListsRoom(room: quiet, name: "Quiet", kind: .space, children: [z1]),
            ])
        try await store.syncGlobalAccountData(
            type: "m.push_rules", content: #"{"global":{"room":[{"rule_id":"!q1:example.org","default":false,"enabled":true,"actions":[]}]}}"#)
        let mention = #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#
        try await store.sync([
            ListsMessage("$m1", in: m1, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
            ListsMessage("$m3", in: m3, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
            ListsMessage("$m2", in: m2, body: "plain"), ListsMessage("$d1", in: d1, body: "plain"),
            ListsMessage("$q1", in: q1, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let rail = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), account: ListsStore.me, choose: { _ in })
        let window = Self.window(for: rail)
        let markOf = { (space: RoomId) in rail.displayed.first { $0.id == space }?.mark }
        let tileOf = { (space: RoomId) in rail.tiles.first { $0.kind == .space(space) } }

        // Act
        await frames.run { rail.displayed.count == 4 && markOf(dots) == .dot && scheduler.state == .paused }
        window.layoutIfNeeded()
        let marks = [mentions, dots, muted, quiet].map(markOf)
        let tilesBefore = rail.tiles
        let dot = try #require(tileOf(dots)).markDotFrame
        let count = tileOf(mentions)?.markCount
        let bare = (tileOf(quiet)?.markDotFrame, tileOf(quiet)?.markCount)
        try await store.sync([ListsMessage("$z1", in: z1, body: "later")])
        await frames.run { markOf(quiet) == .dot && scheduler.state == .paused }
        let rebuilt = zip(tilesBefore, rail.tiles).contains { $0 !== $1 }

        // Assert
        #expect(marks == [.mentions(2), .dot, SpaceTileMark.none, SpaceTileMark.none])
        #expect(count == 2)
        #expect(dot.map { ($0.width, $0.midX) } .map { $0 == (7, 36 + 1.25) } == true)
        #expect(dot.map { abs(abs($0.midY - (tileOf(dots)?.isFlipped == true ? 0 : 36)) - 1.75) < 0.01 } == true)
        #expect(bare.0 == nil && bare.1 == nil)
        #expect(!rebuilt && tileOf(quiet)?.markDotFrame != nil)
        window.close()
        await store.release()
    }

    /// One read of the rail runs one query for the spaces, one for the unread rooms inside every space and one for the
    /// push rules, however many spaces are unread: an unread change anywhere costs the same three statements, never a
    /// query and a push-rule read per space; the marks are each space's own.
    @Test func railReadsEveryMarkWithOneQueryAndThePushRulesOnce() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let id = { (name: String) throws in try RoomId("!\(name):example.org") }
        let spaces = try (0..<4).map { try id("space\($0)") }
        let rooms = try (0..<4).map { try id("room\($0)") }
        try await store.joinAll(
            rooms.map { ListsRoom(room: $0, name: $0.rawValue, members: [ListsStore.alice]) }
                + zip(spaces, rooms).map { ListsRoom(room: $0, name: $0.rawValue, kind: .space, children: [$1]) })
        try await store.syncGlobalAccountData(
            type: "m.push_rules", content: #"{"global":{"room":[{"rule_id":"!room3:example.org","default":false,"enabled":true,"actions":[]}]}}"#)
        let mention = #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#
        try await store.sync(
            rooms.enumerated().map { index, room in
                index == 1
                    ? ListsMessage("$r\(index)", in: room, from: ListsStore.alice, type: "m.room.message", content: mention, at: 1_700_000_100_000)
                    : ListsMessage("$r\(index)", in: room, body: "plain")
            })
        let census = ResourceCensus.standalone()
        let readers = try ReaderPool(store: store.store, connections: ReaderCount(1), profile: .host, sealing: ListsKeys(), census: census)
        let runs = census.tally(CensusName("sqlite.runs"))
        let definition = SpacesRailDefinition(account: ListsStore.me)
        let parameters = SpacesRailParameters(locale: Locale(identifier: "en_US_POSIX"))

        // Act
        runs.start()
        let entries = try await readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
        let counted = runs.stop()
        let marks = spaces.map { space in entries.first { $0.space == space }?.mark }
        let unreadRuns = counted.filter { $0.key.contains("CROSS JOIN space_closure AS c") }.map(\.value.runs)
        let ruleRuns = counted.filter { $0.key.contains("FROM account_data") }.map(\.value.runs)
        let spaceRuns = counted.filter { $0.key.contains("WHERE s.kind = 2") }.map(\.value.runs)
        await store.release()

        // Assert
        #expect(marks == [.dot, .mentions(1), .dot, SpaceTileMark.none])
        #expect(unreadRuns == [1], "\(counted.keys.sorted())")
        #expect(ruleRuns.reduce(0, +) == 1, "\(counted.keys.sorted())")
        #expect(spaceRuns == [1])
    }

    /// The space region rests on whole tiles after every kind of scroll, so no tile is ever cut at rest: a trackpad's
    /// live scroll follows the fingers (it rests mid-tile while it runs) and settles on the nearest pitch when AppKit
    /// says it ended; a mouse wheel's notch moves exactly one pitch; keyboard focus scrolling a tile into view lands on a
    /// pitch; and choosing a space scrolled out of view brings its tile in whole.
    @Test func spaceRegionRestsOnWholeTilesAfterEveryScroll() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let spaces = try (0..<10).map { try RoomId("!space\($0):example.org") }
        try await store.joinAll(spaces.enumerated().map { ListsRoom(room: $1, name: "Space \($0)", kind: .space) })
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let rail = SpacesRailViewController(scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), choose: { _ in })
        let window = Self.window(for: rail, size: NSSize(width: 72, height: 208))
        await frames.run { rail.displayed.count == 10 && scheduler.state == .paused }
        window.layoutIfNeeded()
        let region = rail.scrollingView
        let clip = region.contentView
        let whole = { (offset: CGFloat) in offset.truncatingRemainder(dividingBy: 52) == 0 }
        let shown = { (index: Int) -> Bool in
            let tile = rail.tiles[index]
            return clip.bounds.contains(clip.convert(tile.frame, from: clip.documentView))
        }

        // Act
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: region)
        clip.scroll(to: NSPoint(x: 0, y: 70))
        let duringLive = rail.scrollOffset
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: region)
        let afterLive = rail.scrollOffset
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        region.scrollWheel(with: wheel)
        let afterWheel = rail.scrollOffset
        clip.scroll(to: NSPoint(x: 0, y: 0))
        rail.tiles[6].scrollToVisible(rail.tiles[6].bounds)
        let afterFocus = rail.scrollOffset
        let focused = shown(6)
        clip.scroll(to: NSPoint(x: 0, y: 0))
        rail.mark(spaces[9])
        let afterChoosing = rail.scrollOffset
        let chosen = shown(9)

        // Assert
        #expect(duringLive == 70)
        #expect(afterLive == 52)
        #expect(afterWheel == 104)
        #expect(whole(afterFocus) && focused)
        #expect(whole(afterChoosing) && chosen && afterChoosing == 6 * 52)
        window.close()
        await store.release()
    }

    /// The region gives back each tile's photo subscription when it builds its tiles again (a space renamed) and when it
    /// goes, so no photo interest outlives its tile. The window lets go of the region inside an autorelease pool, so
    /// dropping the last reference frees it at once.
    @Test func spacePhotosAreGivenBackOnRebuildAndWhenTheRegionGoes() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let first = try RoomId("!first:example.org"), second = try RoomId("!second:example.org")
        try await store.joinAll([
            ListsRoom(room: first, name: "First", kind: .space, avatar: "first"), ListsRoom(room: second, name: "Second", kind: .space, avatar: "second"),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let avatars = RecordingRoomAvatars()
        var rail: SpacesRailViewController? = SpacesRailViewController(
            scheduler: scheduler, reader: store.readers, feed: store.feed, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars, choose: { _ in })
        let window = Self.window(for: try #require(rail))
        await frames.run { rail?.displayed.count == 2 && scheduler.state == .paused }
        let firstAsked = avatars.asked.count

        // Act
        try await store.sync(
            [],
            state: [ListsMessage("$rename", in: first, from: ListsStore.alice, type: "m.room.name", content: #"{"name":"Renamed"}"#, at: 1_700_000_001_000, stateKey: "")])
        await frames.run { rail?.title(at: 0) == "Renamed" || rail?.title(at: 1) == "Renamed" }
        await frames.run { scheduler.state == .paused }
        let afterRebuild = (avatars.asked.count, avatars.released.count)
        autoreleasepool {
            window.contentViewController = nil
            window.close()
        }
        weak let gone = rail
        rail = nil
        let freed = gone == nil
        let released = avatars.released.count
        await store.release()

        // Assert
        #expect(firstAsked == 2)
        #expect(afterRebuild == (4, 2))
        #expect(freed)
        #expect(released == 4)
    }

    /// Zoe's photo.
    static let zoePhoto = "mxc://example.org/zoe"
    /// Xia's photo.
    static let xiaPhoto = "mxc://example.org/xia"
    /// Yan's photo.
    static let yanPhoto = "mxc://example.org/yan"

    /// A direct conversation's row draws the right people (C28): a one-to-one conversation its one other member, joined
    /// or invited, with that person's photo from their member event; a group the first of its other members by user ID,
    /// joined or invited (never the account, never someone who left), with that person's photo and the number of others,
    /// even when the group is named.
    @Test func directConversationsNameTheirPeopleFromTheStore() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let pair = try RoomId("!pair:example.org"), trio = try RoomId("!trio:example.org")
        let zoe = try UserId("@zoe:example.org"), yan = try UserId("@yan:example.org"), xia = try UserId("@xia:example.org"), abe = try UserId("@abe:example.org")
        try await store.joinAll([ListsRoom(room: pair, name: "Zoe", members: [zoe]), ListsRoom(room: trio, name: "Trio", members: [zoe, yan])])
        let member = { (id: String, room: RoomId, user: UserId, content: String) in
            ListsMessage(id, in: room, from: user, type: "m.room.member", content: content, at: 1_700_000_002_000, stateKey: user.rawValue)
        }
        try await store.sync(
            [],
            state: [
                member("$zoe-photo", pair, zoe, #"{"membership":"join","displayname":"Zoe","avatar_url":"\#(Self.zoePhoto)"}"#),
                member("$xia", trio, xia, #"{"membership":"invite","avatar_url":"\#(Self.xiaPhoto)"}"#),
                member("$abe", trio, abe, #"{"membership":"leave"}"#),
                member("$yan-photo", trio, yan, #"{"membership":"join","displayname":"Yan","avatar_url":"\#(Self.yanPhoto)"}"#),
            ])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@zoe:example.org":["!pair:example.org","!trio:example.org"]}"#)
        let window = RoomListWindow(store: store)
        let list = window.list

        // Act
        await window.run { list.displayed.count == 2 && list.displayed.allSatisfy { $0.directness == .direct } && window.scheduler.state == .paused }
        let item = { (room: RoomId) in list.displayed.first { $0.id == room } }
        let one = item(pair), group = item(trio)
        let zoePhoto = try MxcUri(Self.zoePhoto), xiaPhoto = try MxcUri(Self.xiaPhoto)
        window.close()
        await store.release()

        // Assert
        #expect(one?.directPeer == zoe && one?.groupLead == nil && one?.personAvatar == zoePhoto)
        #expect(group?.directPeer == nil && group?.groupLead == xia && group?.otherMembers == 3)
        #expect(group?.personAvatar == xiaPhoto)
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
        results.choose(try EventId("$new"))

        // Assert
        #expect(results.displayed.map(\.hit.event) == [try EventId("$new"), try EventId("$old")])
        #expect(results.displayed.allSatisfy { $0.coverage == .partialHistory })
        #expect(results.statusText == nil)
        #expect(opened == [.event(ListsStore.account, room, try EventId("$new"), .main)])
        window.close()
        await store.release()
    }

    /// The room list's rows pass the audit: each reads its name, its unread count and its preview through the button
    /// inside the row (the row view, which AppKit serves as the row's cell, reads nothing itself), and the list offers
    /// the "Update list" action.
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
        let row = report.elements.first { $0.element is RowPressTarget && $0.label.contains("Audited") }
        let listActions = window.list.table.accessibilityCustomActions()?.map(\.name) ?? []

        // Assert
        #expect(report.findings.isEmpty)
        #expect(row?.role == .cell)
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
