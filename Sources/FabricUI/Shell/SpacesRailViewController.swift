package import FabricNotify
package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricStore
package import FabricComponents
internal import FabricStrings
internal import FabricSync

/// The rail's space region (DESIGN.md 3.3.4, C31, ES 1.8.2): the account's joined top-level spaces as Slack's workspace
/// switcher tiles, 36 pt on a 52 pt pitch, each centred in its pitch, in a scroll view with no scroller that always
/// rests on whole pitches, so no tile is ever cut at rest: a mouse wheel moves a pitch a notch, a trackpad or scroller
/// scroll settles on the nearest pitch when it ends, and every other scroll (keyboard focus, a chosen tile scrolled into
/// view) lands on a pitch. Updated once per frame through the live query. A tile shows the space's photo, or its
/// monogram until the photo arrives, and its mark (3.5.3). Clicking a tile chooses that space as the list's scope;
/// clicking the chosen tile again shows every conversation (3.5.1); a chosen tile is scrolled into view.
///
/// The rail's space viewport, under the tabs and the hairline below Mentions, hosts the region's
/// view, so the tiles scroll under the fixed tabs; Home, DMs and Mentions are the rail's tabs, not rows of this region.
///
/// ```swift
/// let spaces = SpacesRailViewController(scheduler: scheduler, reader: pool, feed: feed, locale: locale, avatars: avatars) { list.setFilter($0) }
/// rail.showSpaces(spaces)
/// ```
package final class SpacesRailViewController: NSViewController, FrameClient {
    /// The live query.
    private let query: LiveQuery<SpacesRailDefinition>
    /// The Mentions tab count's live query, started only after the region's first frame (`countStart`).
    private let mentionsQuery: LiveQuery<ActivityBadgeDefinition>
    /// Where the count's query stands: never before the window's first frame is drawn (the launch path reads only what
    /// the first frame shows).
    private var countStart = MentionsCountStart.waitingForFirstFrame
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale titles are formatted in.
    private let locale: Locale
    /// Where a chosen filter goes.
    package var choose: (RoomListFilter) -> Void
    /// The scroll view with no scroller.
    private let scrollView = WindowFieldSurface.RailScrollView(measure: RailSpaceLayout.measure)
    /// Where space photos come from, while its owner holds it.
    private weak var avatars: (any RoomAvatarImages)?
    /// The photo subscriptions of the shown tiles.
    private var photoTokens: [RoomId: (uri: MxcUri, token: MediaInterestToken)] = [:]
    /// The observations of a live scroll's start and end: the region follows a trackpad freely, then settles on a whole
    /// pitch.
    private var liveScroll: [NotificationObservation] = []
    /// The tiles' flipped document view.
    private let document = FlippedClearView()
    /// The tiles, in the order of `displayed`.
    package private(set) var tiles: [RailTileButton] = []
    /// The spaces the region shows.
    package private(set) var displayed: [SpaceRailItem] = []
    /// How tall the tiles stand, all of them, in whole pitches: what the region needs to show every tile.
    package var contentHeight: CGFloat {
        CGFloat(tiles.count) * FabricMetric[.railSpacePitch]
    }
    /// Hears that the tiles were built again (the region they lie in sizes itself to them).
    package var tilesChanged: () -> Void = {}
    /// Whether the spaces query has answered once: until then the region is pending, not empty (C-14).
    package private(set) var hasRead = false
    /// Whether the region shows under the tabs: while it has spaces, and while its first read is pending, so a read
    /// that has not answered never looks like an account with no spaces.
    package var showsRegion: Bool {
        !displayed.isEmpty || !hasRead
    }
    /// The two placeholder tiles shown after C38's 150 ms while the first read is pending.
    package private(set) var pendingTiles: SkeletonPlaceholderView?
    /// The clock C38's delay is read on; without one the placeholder shows at once.
    private let clock: (any InstantClock)?
    /// C38's delay before the placeholder tiles.
    private let pendingDelay = ModelTasks()
    /// The account's rooms with a highlight, as last read: the rail's Mentions tab count (DESIGN.md 3.5.3); nil until its
    /// query, which starts after the first frame, first answers, while the tab shows no count rather than a wrong one.
    package private(set) var activityBadge: ActivityBadge = .none
    /// Hears that the Mentions tab's count changed.
    package var activityBadgeChanged: (ActivityBadge) -> Void = { _ in }
    /// The chosen space, if one is the list's scope.
    package private(set) var chosen: RoomId?
    /// Whether the tiles take clicks: false while the window's account is locked (3.3.4), when they are drawn disabled,
    /// at the opacity of the rail's other disabled tiles.
    package var isEnabled = true {
        didSet {
            tiles.forEach(applyEnabled(to:))
        }
    }
    /// The display options' contrast the tiles draw at, which the rail hosting the region gives it: under Increase
    /// Contrast the tiles' faces, initials, rings, dots and counts take their increased-contrast values (C31, 2.9.9).
    package var contrast = ContrastSetting.standard {
        didSet {
            guard contrast != oldValue else {
                return
            }
            tiles.forEach(applyContrast(to:))
        }
    }
    /// Called after the shown spaces changed (the rail's hairline follows whether there are any).
    package var spacesChanged: (Bool) -> Void = { _ in }
    /// The space menu of a tile ([S5]: Space Details…), opened by a secondary click on it.
    package var spaceMenu: (RoomId) -> NSMenu? = { _ in nil } {
        didSet {
            rebuildTiles()
        }
    }
    /// The spaces the last application brought, waiting for the frame.
    private var target: [SpaceRailItem] = []
    /// Whether the query has brought an output, which the next frame applies as the first read's answer.
    private var answered = false
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A region reading `reader`'s snapshots on `feed`'s commits, applying at `scheduler`'s frames.
    package init(
        scheduler: any FrameScheduling, reader: any SnapshotReading, feed: ChangeFeed, locale: Locale, account: UserId? = nil,
        avatars: (any RoomAvatarImages)? = nil, clock: (any InstantClock)? = nil, choose: @escaping (RoomListFilter) -> Void
    ) {
        self.clock = clock
        self.scheduler = scheduler
        self.locale = locale
        self.avatars = avatars
        self.choose = choose
        query = LiveQuery(
            definition: SpacesRailDefinition(account: account), parameters: SpacesRailParameters(locale: locale), reader: reader, feed: feed, scheduler: scheduler)
        mentionsQuery = LiveQuery(
            definition: ActivityBadgeDefinition(), parameters: ActivityBadgeParameters(), reader: reader, feed: feed, scheduler: scheduler)
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the scroll view and starts the query.
    package override func loadView() {
        scrollView.documentView = document
        scrollView.setAccessibilityLabel(L10n.spacesRailLabel())
        document.setAccessibilityRole(.list)
        document.setAccessibilityLabel(L10n.spacesRailLabel())
        view = scrollView
        liveScroll = [
            NotificationObservation(center: .default, names: [NSScrollView.willStartLiveScrollNotification], object: scrollView, delivery: .duringPost) { [weak scrollView = self.scrollView] in
                scrollView?.isLiveScrolling = true
            },
            NotificationObservation(center: .default, names: [NSScrollView.didEndLiveScrollNotification], object: scrollView, delivery: .duringPost) {
                [weak self] in
                self?.scrollView.isLiveScrolling = false
                self?.settle()
            },
        ]
        query.start { [weak self] application in
            self?.applied(application)
        }
        awaitFirstRead()
    }

    /// Shows the placeholder tiles once C38's delay has passed while the first read still has not answered.
    private func awaitFirstRead() {
        guard !hasRead else {
            return
        }
        guard let clock else {
            showPendingTiles()
            return
        }
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        pendingDelay.spawn { [weak self] in
            guard (try? await clock.sleep(until: deadline)) != nil, let self, !self.hasRead else {
                return
            }
            self.showPendingTiles()
        }
    }

    /// Two tiles' worth of placeholder in the first two pitches, read as one loading element.
    private func showPendingTiles() {
        let side = FabricMetric[.railSpaceTile]
        let width = scrollView.bounds.width > 0 ? scrollView.bounds.width : FabricMetric[.railWidth]
        let x = ((width - side) / 2).rounded()
        let shapes = (0..<2).map { index in
            SkeletonPlaceholderShape(frame: CGRect(x: x, y: RailSpaceLayout.tileTop(at: index), width: side, height: side), radius: FabricMetric[.railTileRadius])
        }
        let contrast = self.contrast
        let pending = SkeletonPlaceholderView(
            shapes: shapes, fade: .none, label: L10n.spacesRailLoading(), frame: CGRect(x: 0, y: 0, width: width, height: RailSpaceLayout.tileTop(at: 2)),
            ink: { _ in FabricColor.color(.theme(.railTileHover), contrast: contrast) })
        pendingTiles?.removeFromSuperview()
        pendingTiles = pending
        document.addSubview(pending)
    }

    /// The first read answered: the placeholder goes, and the region shows only if there are spaces.
    private func finishFirstRead() {
        guard !hasRead else {
            return
        }
        hasRead = true
        pendingDelay.cancelAll()
        pendingTiles?.removeFromSuperview()
        pendingTiles = nil
    }

    /// Releases the photo subscriptions.
    isolated deinit {
        releasePhotos()
    }

    /// Settles the region on the nearest whole pitch after a scroll, so no tile is left cut by its edges.
    package func settle() {
        let clip = scrollView.contentView
        let maximum = max((document.frame.height - clip.bounds.height), 0)
        let target = RailSpaceLayout.settled(offset: clip.bounds.minY, maximum: maximum)
        guard abs(target - clip.bounds.minY) > 0.5 else {
            return
        }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The region's scroll offset: how far its document is scrolled up (tests read it back).
    package var scrollOffset: CGFloat {
        scrollView.contentView.bounds.minY
    }

    /// Moves the region as a mouse wheel's notches of `scrollingDeltaY` do (tests drive a notch without an event, whose
    /// delta the Mac's scroll settings decide).
    package func wheel(scrollingDeltaY delta: CGFloat) {
        scrollView.step(scrollingDeltaY: delta)
    }

    /// The region's scroll view (tests drive its scrolls).
    package var scrollingView: NSScrollView {
        scrollView
    }

    /// A partially visible tile that has lost its top keeps its count offscreen with it.
    func placeBadges(in clip: CGRect, clearOfFades clear: CGRect) {
        for tile in tiles {
            let top = tile.frame.minY
            tile.spaceBadgeArea = top >= clip.minY && top < clip.maxY ? tile.convert(clear, from: document) : .zero
        }
    }

    /// Lays the tiles out on the pitch, centred in the column.
    package override func viewDidLayout() {
        super.viewDidLayout()
        layoutTiles()
    }

    /// Applies the spaces that arrived: a change of marks alone marks the tiles it changes; any other change builds the
    /// tiles again.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        advanceCountStart()
        let firstAnswer = answered && !hasRead
        if firstAnswer {
            finishFirstRead()
        }
        guard target != displayed else {
            if firstAnswer {
                spacesChanged(showsRegion)
            }
            return
        }
        let marksOnly = target.map(\.id) == displayed.map(\.id) && target.map(\.title) == displayed.map(\.title)
            && target.map(\.avatar) == displayed.map(\.avatar)
        displayed = target
        if marksOnly {
            for (tile, item) in zip(tiles, displayed) {
                tile.spaceMark = item.mark
            }
        } else {
            rebuildTiles()
        }
        spacesChanged(showsRegion)
    }

    /// The title of the space at `index` of `displayed`.
    package func title(at index: Int) -> String? {
        displayed.indices.contains(index) ? RoomListText.title(displayed[index].title, locale: locale) : nil
    }

    /// Clicks the tile of `space`, as a person would: chooses it, or shows every conversation when it was chosen. The
    /// ring moves when the window shows the chosen rows (`mark(_:)`), in the same frame (DECISIONS.md, Motion), never
    /// on the click.
    package func click(_ space: RoomId) {
        guard isEnabled else {
            return
        }
        choose(chosen == space ? .all : .space(space))
    }

    /// Rings `space`'s tile as the chosen scope (Go › Space 1 to 9 filter the list themselves), or no tile, and scrolls
    /// the chosen tile into view on whole pitches, so a space chosen by key, from the menu or by a link shows its ring.
    package func mark(_ space: RoomId?) {
        chosen = space
        for tile in tiles {
            if case .space(let id) = tile.kind {
                tile.isChosen = id == chosen
            }
        }
        revealChosen()
    }

    /// Scrolls the chosen tile into view, whole tiles only: the region moves just enough pitches that the tile's pitch
    /// lies inside it.
    private func revealChosen() {
        guard let chosen, let index = displayed.firstIndex(where: { $0.id == chosen }) else {
            return
        }
        let clip = scrollView.contentView
        let maximum = max(document.frame.height - clip.bounds.height, 0)
        let target = RailSpaceLayout.revealing(index: index, offset: clip.bounds.minY, visible: clip.bounds.height, maximum: maximum)
        guard abs(target - clip.bounds.minY) > 0.5 else {
            return
        }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<SpacesRailOutput>) {
        guard case .output(let output, _) = application else {
            return
        }
        answered = true
        target = output.items
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// The region's first frame asks for one more; at that next frame, after the window's first frame is drawn, the
    /// Mentions count's query starts.
    private func advanceCountStart() {
        switch countStart {
        case .waitingForFirstFrame:
            countStart = .startingAtNextFrame
            frameRequest = .pending
            scheduler.requestFrame(for: self)
        case .startingAtNextFrame:
            countStart = .started
            mentionsQuery.start { [weak self] application in
                guard case .output(let count, _) = application, let self, count != self.activityBadge else {
                    return
                }
                self.activityBadge = count
                self.activityBadgeChanged(count)
            }
        case .started:
            break
        }
    }

    /// Gives the photo subscriptions back to their source while it is alive.
    private func releasePhotos() {
        if let avatars {
            photoTokens.values.forEach { avatars.release($0.token) }
        }
        photoTokens = [:]
    }

    /// Draws `tile` at the region's contrast.
    private func applyContrast(to tile: RailTileButton) {
        tile.contrast = contrast
    }

    /// Enables `tile`, or disables it and draws it disabled without its mark.
    private func applyEnabled(to tile: RailTileButton) {
        tile.isEnabled = isEnabled
        tile.hidesMarks = !isEnabled
        tile.alphaValue = isEnabled ? 1 : RailView.lockedAlpha
    }

    /// One tile per shown space, in order: the monogram at once, the photo when it is decoded. A space shown before keeps
    /// its tile (C-144): its title, mark and photo change in place, so keyboard focus and the region's scroll stay where
    /// they were; the tile of a space that goes passes the keyboard to the nearest tile left. The chosen tile is scrolled
    /// into view only when the spaces or their order changed.
    private func rebuildTiles() {
        let before = tiles
        let focusWindow = isViewLoaded ? FormKit.window(of: view) : nil
        let focusedIndex = focusWindow.flatMap { window in before.firstIndex { window.firstResponder === $0 } }
        var kept: [RoomId: RailTileButton] = [:]
        for tile in before {
            if case .space(let id) = tile.kind {
                kept[id] = tile
            }
        }
        let titles = displayed.indices.map { title(at: $0) ?? "" }
        let faces = SpaceTileInitials.faces(of: zip(titles, displayed).map { (name: $0, roomID: $1.id.rawValue) }, locale: locale)
        tiles = displayed.enumerated().map { index, item in
            let tile = kept.removeValue(forKey: item.id) ?? makeTile(for: item.id)
            tile.contrast = contrast
            let samePhoto = item.avatar != nil && photoTokens[item.id]?.uri == item.avatar
            tile.show(space: item.id, name: titles[index], label: titles[index], locale: locale, face: faces[index], keepingPhoto: samePhoto)
            if !samePhoto {
                subscribePhoto(of: tile, space: item.id, uri: item.avatar)
            }
            tile.isChosen = item.id == chosen
            tile.spaceMark = item.mark
            tile.menu = spaceMenu(item.id)
            applyEnabled(to: tile)
            return tile
        }
        for (id, gone) in kept {
            releasePhoto(of: id)
            gone.removeFromSuperview()
        }
        if let chosen, !displayed.contains(where: { $0.id == chosen }) {
            self.chosen = nil
        }
        layoutTiles()
        if let focusedIndex, let focusWindow, !tiles.contains(before[focusedIndex]), !tiles.isEmpty {
            focusWindow.makeFirstResponder(tiles[min(focusedIndex, tiles.count - 1)])
        }
        if before.map(\.kind) != tiles.map(\.kind) {
            revealChosen()
        }
        tilesChanged()
    }

    /// A new tile for `space`, clicking through the region and placed in its document.
    private func makeTile(for space: RoomId) -> RailTileButton {
        let tile = RailTileButton(kind: .space(space))
        tile.target = self
        tile.action = #selector(tileClicked(_:))
        document.addSubview(tile)
        return tile
    }

    /// Asks for `uri` as `space`'s photo on `tile`, giving back the photo it asked for before; none without `uri`.
    private func subscribePhoto(of tile: RailTileButton, space: RoomId, uri: MxcUri?) {
        releasePhoto(of: space)
        guard let uri, let avatars else {
            return
        }
        let pixels = Int((tile.bounds.width * 2).rounded())
        let token = avatars.subscribe(uri, pixels: pixels) { [weak tile] image in tile?.show(photo: image) }
        photoTokens[space] = (uri: uri, token: token)
    }

    /// Gives back `space`'s photo subscription, if any.
    private func releasePhoto(of space: RoomId) {
        if let held = photoTokens.removeValue(forKey: space) {
            avatars?.release(held.token)
        }
    }

    /// Frames the document and the tiles: each tile centred in its pitch, so the region, sized to whole pitches, shows
    /// whole tiles with half a gap above the first and below the last.
    private func layoutTiles() {
        let side = FabricMetric[.railSpaceTile]
        let pitch = FabricMetric[.railSpacePitch]
        let width = scrollView.bounds.width
        let height = max(CGFloat(tiles.count) * pitch, scrollView.bounds.height)
        document.frame = CGRect(x: 0, y: 0, width: width, height: height)
        for (index, tile) in tiles.enumerated() {
            tile.frame = CGRect(x: ((width - side) / 2).rounded(), y: RailSpaceLayout.tileTop(at: index), width: side, height: side)
        }
    }

    /// A space tile was clicked.
    @objc private func tileClicked(_ sender: RailTileButton) {
        guard case .space(let space) = sender.kind else {
            return
        }
        click(space)
    }
}

/// The rail spacing tokens resolved for the shared viewport.
nonisolated package enum RailSpaceLayout {
    /// The geometry used by the viewport, document and scrolling.
    package static let measure = WindowFieldSurface.RailPitch(
        pitch: FabricMetric[.railSpacePitch], tileSide: FabricMetric[.railSpaceTile],
        firstTileTop: FabricMetric[.railSpaceTop], fadeWidth: FabricMetric[.railSpaceFade])

    /// The gap between two tiles.
    package static var gap: CGFloat { measure.gap }
    /// The space where the fades cover a clipped tile.
    package static var fadeReach: CGFloat { measure.fadeReach }
    /// The offset of the tile from the top of the document.
    package static func tileTop(at index: Int) -> CGFloat { measure.tileTop(at: index) }
    /// The whole pitches fitting in a column.
    package static func region(columnHeight: CGFloat) -> ClosedRange<CGFloat> { measure.region(columnHeight: columnHeight) }
    /// The closest tile pitch to the requested offset.
    package static func settled(offset: CGFloat, maximum: CGFloat) -> CGFloat { measure.settled(offset: offset, maximum: maximum) }
    /// The offset that reveals the tile at the given index.
    package static func revealing(index: Int, offset: CGFloat, visible: CGFloat, maximum: CGFloat) -> CGFloat {
        measure.revealing(index: index, offset: offset, visible: visible, maximum: maximum)
    }
}

/// Where the Mentions tab count's query stands.
nonisolated private enum MentionsCountStart {
    /// The region has drawn no frame yet.
    case waitingForFirstFrame
    /// It drew its first: the query starts at the next frame.
    case startingAtNextFrame
    /// The query runs.
    case started
}
