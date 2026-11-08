package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricStrings
internal import FabricSync

/// The rail's space region (DESIGN.md 3.3.4, C31, ES 1.8.2): the account's joined top-level spaces as 36 pt tiles on a
/// 48 pt pitch in a scroll view with no scroller, updated once per frame through the live query. Clicking a tile
/// chooses that space as the list's scope; clicking the chosen tile again shows every conversation (3.5.1).
///
/// The rail (`RailView`) hosts the region's view between its hairline and the + circle; Home, DMs and Mentions are the
/// rail's tabs, not rows of this region.
///
/// ```swift
/// let spaces = SpacesRailViewController(scheduler: scheduler, reader: pool, feed: feed, locale: locale) { list.setFilter($0) }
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
    /// The tiles' flipped document view.
    private let document = RailSpaceDocument()
    /// The tiles, in the order of `displayed`.
    package private(set) var tiles: [RailTileButton] = []
    /// The spaces the region shows.
    package private(set) var displayed: [SpaceRailItem] = []
    /// The chosen space, if one is the list's scope.
    package private(set) var chosen: RoomId?
    /// Whether the tiles take clicks: false while the window's account is locked (3.3.4), when they are drawn disabled,
    /// at the opacity of the rail's other disabled tiles.
    package var isEnabled = true {
        didSet {
            tiles.forEach(applyEnabled(to:))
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
    package init(scheduler: any FrameScheduling, reader: any SnapshotReading, feed: ChangeFeed, locale: Locale, choose: @escaping (RoomListFilter) -> Void) {
        self.scheduler = scheduler
        self.locale = locale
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
        query.start { [weak self] application in
            self?.applied(application)
        }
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

    /// Enables `tile`, or disables it and draws it disabled.
    private func applyEnabled(to tile: RailTileButton) {
        tile.isEnabled = isEnabled
        tile.alphaValue = isEnabled ? 1 : RailView.lockedAlpha
    }

    /// One tile per shown space, in order.
    private func rebuildTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        tiles = displayed.enumerated().map { index, item in
            let tile = RailTileButton(kind: .space(item.id))
            let title = title(at: index) ?? ""
            tile.show(avatar: .roomMonogram(roomID: item.id.rawValue, name: title), label: title)
            tile.isChosen = item.id == chosen
            tile.target = self
            tile.action = #selector(tileClicked(_:))
            tile.menu = spaceMenu(item.id)
            applyEnabled(to: tile)
            document.addSubview(tile)
            return tile
        }
        if let chosen, !displayed.contains(where: { $0.id == chosen }) {
            self.chosen = nil
        }
        layoutTiles()
    }

    /// Frames the document and the tiles: the first tile 6 pt into the region (y 294 in the window), then the pitch.
    private func layoutTiles() {
        let side = FabricMetric[.railTile]
        let pitch = FabricMetric[.railSpacePitch]
        let lead = FabricMetric[.railSpaceTop] / 2
        let width = scrollView.bounds.width
        let height = max(lead + CGFloat(tiles.count) * pitch, scrollView.bounds.height)
        document.frame = CGRect(x: 0, y: 0, width: width, height: height)
        for (index, tile) in tiles.enumerated() {
            tile.frame = CGRect(x: (width - side) / 2, y: lead + CGFloat(index) * pitch, width: side, height: side)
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

/// The space region's document view, flipped so the tiles run down from its top.
private final class RailSpaceDocument: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
