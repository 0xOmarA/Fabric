package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricStrings
internal import FabricSync

/// The rail's space region (DESIGN.md 3.3.4, C31, ES 1.8.2): the account's joined top-level spaces as Slack's workspace
/// switcher tiles, 32 pt on a 52 pt pitch, each centred in its pitch, in a scroll view with no scroller that settles on
/// whole pitches, updated once per frame through the live query. A tile shows the space's photo, or its monogram until
/// the photo arrives. Clicking a tile chooses that space as the list's scope; clicking the chosen tile again shows every
/// conversation (3.5.1).
///
/// The rail (`RailView`) hosts the region's view between its hairline and the + circle; Home, DMs and Mentions are the
/// rail's tabs, not rows of this region.
///
/// ```swift
/// let spaces = SpacesRailViewController(scheduler: scheduler, reader: pool, feed: feed, locale: locale, avatars: avatars) { list.setFilter($0) }
/// rail.showSpaces(spaces.view)
/// ```
package final class SpacesRailViewController: NSViewController, FrameClient {
    /// The live query.
    private let query: LiveQuery<SpacesRailDefinition>
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale titles are formatted in.
    private let locale: Locale
    /// Where a chosen filter goes.
    package var choose: (RoomListFilter) -> Void
    /// The scroll view with no scroller.
    private let scrollView = NSScrollView()
    /// Where space photos come from, while its owner holds it.
    private weak var avatars: (any RoomAvatarImages)?
    /// The photo subscriptions of the shown tiles.
    private var photoTokens: [MediaInterestToken] = []
    /// The observation of a scroll's end, which settles the region on a whole pitch.
    private var scrollEnd: NotificationObservation?
    /// The tiles' flipped document view.
    private let document = RailSpaceDocument()
    /// The tiles, in the order of `displayed`.
    package private(set) var tiles: [RailTileButton] = []
    /// The spaces the region shows.
    package private(set) var displayed: [SpaceRailItem] = []
    /// The chosen space, if one is the list's scope.
    package private(set) var chosen: RoomId?
    /// Whether the tiles take clicks: false while the window's account is locked (3.3.4).
    package var isEnabled = true {
        didSet {
            tiles.forEach { $0.isEnabled = isEnabled }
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
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A region reading `reader`'s snapshots on `feed`'s commits, applying at `scheduler`'s frames.
    package init(
        scheduler: any FrameScheduling, reader: any SnapshotReading, feed: ChangeFeed, locale: Locale, avatars: (any RoomAvatarImages)? = nil,
        choose: @escaping (RoomListFilter) -> Void
    ) {
        self.scheduler = scheduler
        self.locale = locale
        self.avatars = avatars
        self.choose = choose
        query = LiveQuery(definition: SpacesRailDefinition(), parameters: SpacesRailParameters(locale: locale), reader: reader, feed: feed, scheduler: scheduler)
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the scroll view and starts the query.
    package override func loadView() {
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = document
        scrollView.setAccessibilityLabel(L10n.spacesRailLabel())
        document.setAccessibilityRole(.list)
        document.setAccessibilityLabel(L10n.spacesRailLabel())
        view = scrollView
        scrollEnd = NotificationObservation(center: .default, names: [NSScrollView.didEndLiveScrollNotification], object: scrollView, delivery: .duringPost) {
            [weak self] in
            self?.settle()
        }
        query.start { [weak self] application in
            self?.applied(application)
        }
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

    /// Lays the tiles out on the pitch, centred on x 36.
    package override func viewDidLayout() {
        super.viewDidLayout()
        layoutTiles()
    }

    /// Applies the spaces that arrived.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        guard target != displayed else {
            return
        }
        displayed = target
        rebuildTiles()
        spacesChanged(!displayed.isEmpty)
    }

    /// The title of the space at `index` of `displayed`.
    package func title(at index: Int) -> String? {
        displayed.indices.contains(index) ? RoomListText.title(displayed[index].title, locale: locale) : nil
    }

    /// Clicks the tile of `space`, as a person would: chooses it, or shows every conversation when it was chosen.
    package func click(_ space: RoomId) {
        guard isEnabled else {
            return
        }
        if chosen == space {
            mark(nil)
            choose(.all)
        } else {
            mark(space)
            choose(.space(space))
        }
    }

    /// Rings `space`'s tile as the chosen scope (Go › Space 1 to 9 filter the list themselves), or no tile.
    package func mark(_ space: RoomId?) {
        chosen = space
        for tile in tiles {
            if case .space(let id) = tile.kind {
                tile.isChosen = id == chosen
            }
        }
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<SpacesRailOutput>) {
        guard case .output(let output, _) = application else {
            return
        }
        target = output.items
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// Gives the photo subscriptions back to their source while it is alive.
    private func releasePhotos() {
        if let avatars {
            photoTokens.forEach(avatars.release)
        }
        photoTokens = []
    }

    /// One tile per shown space, in order: the monogram at once, the photo when it is decoded.
    private func rebuildTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        releasePhotos()
        tiles = displayed.enumerated().map { index, item in
            let tile = RailTileButton(kind: .space(item.id))
            let title = title(at: index) ?? ""
            tile.show(space: item.id, name: title, label: title, locale: locale)
            if let uri = item.avatar, let avatars {
                let pixels = Int((tile.bounds.width * 2).rounded())
                photoTokens.append(avatars.subscribe(uri, pixels: pixels) { [weak tile] image in tile?.show(photo: image) })
            }
            tile.isChosen = item.id == chosen
            tile.target = self
            tile.action = #selector(tileClicked(_:))
            tile.menu = spaceMenu(item.id)
            tile.isEnabled = isEnabled
            document.addSubview(tile)
            return tile
        }
        if let chosen, !displayed.contains(where: { $0.id == chosen }) {
            self.chosen = nil
        }
        layoutTiles()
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

/// The space region's geometry (DESIGN.md 3.3.4, C31): Slack's workspace switcher's 32 pt tiles on a 52 pt pitch, each
/// centred in its pitch, in a region of whole pitches that starts so the first tile sits `railSpaceTop` under the
/// hairline and ends at least `railSpaceFade` above the +.
nonisolated package enum RailSpaceLayout {
    /// The gap between two tiles.
    package static var gap: CGFloat {
        FabricMetric[.railSpacePitch] - FabricMetric[.railSpaceTile]
    }

    /// The top of the tile at `index` in the region's document.
    package static func tileTop(at index: Int) -> CGFloat {
        CGFloat(index) * FabricMetric[.railSpacePitch] + gap / 2
    }

    /// The region's top and bottom in the rail, from the hairline's top and the +'s top: whole pitches, never a cut tile.
    package static func region(hairlineTop: CGFloat, createTop: CGFloat) -> ClosedRange<CGFloat> {
        let pitch = FabricMetric[.railSpacePitch]
        let top = hairlineTop + FabricMetric[.railSpaceTop] - gap / 2
        let room = max(createTop - FabricMetric[.railSpaceFade] - top, 0)
        return top...(top + (room / pitch).rounded(.down) * pitch)
    }

    /// How far the fades over the region's clipped edges reach: the half gap, so a fade never lies over a tile at rest.
    package static var fadeReach: CGFloat {
        min(FabricMetric[.railSpaceFade], gap / 2)
    }

    /// The scroll offset a scroll that ended at `offset` settles on: the nearest whole pitch, or the end of the document
    /// (`maximum`) when that is nearer.
    package static func settled(offset: CGFloat, maximum: CGFloat) -> CGFloat {
        let pitch = FabricMetric[.railSpacePitch]
        let nearest = min((offset / pitch).rounded() * pitch, maximum)
        return abs(maximum - offset) < abs(nearest - offset) ? maximum : max(nearest, 0)
    }
}

/// The space region's document view, flipped so the tiles run down from its top.
private final class RailSpaceDocument: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
