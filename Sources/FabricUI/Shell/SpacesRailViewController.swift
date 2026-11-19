package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricStore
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
/// The rail's space region (`RailSpaceRegion`, under the tabs and the hairline below Mentions) hosts the region's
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
    private let mentionsQuery: LiveQuery<MentionedRoomsDefinition>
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
    private let scrollView = RailSpaceScrollView()
    /// Where space photos come from, while its owner holds it.
    private weak var avatars: (any RoomAvatarImages)?
    /// The photo subscriptions of the shown tiles.
    private var photoTokens: [MediaInterestToken] = []
    /// The observations of a live scroll's start and end: the region follows a trackpad freely, then settles on a whole
    /// pitch.
    private var liveScroll: [NotificationObservation] = []
    /// The tiles' flipped document view.
    private let document = RailSpaceDocument()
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
    /// The account's rooms with a highlight, as last read: the rail's Mentions tab count (DESIGN.md 3.5.3); nil until its
    /// query, which starts after the first frame, first answers, while the tab shows no count rather than a wrong one.
    package private(set) var mentionedRooms: Int?
    /// Hears that the Mentions tab's count changed.
    package var mentionedRoomsChanged: (Int?) -> Void = { _ in }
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
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A region reading `reader`'s snapshots on `feed`'s commits, applying at `scheduler`'s frames.
    package init(
        scheduler: any FrameScheduling, reader: any SnapshotReading, feed: ChangeFeed, locale: Locale, account: UserId? = nil,
        avatars: (any RoomAvatarImages)? = nil, choose: @escaping (RoomListFilter) -> Void
    ) {
        self.scheduler = scheduler
        self.locale = locale
        self.avatars = avatars
        self.choose = choose
        query = LiveQuery(
            definition: SpacesRailDefinition(account: account), parameters: SpacesRailParameters(locale: locale), reader: reader, feed: feed, scheduler: scheduler)
        mentionsQuery = LiveQuery(
            definition: MentionedRoomsDefinition(account: account), parameters: MentionedRoomsParameters(), reader: reader, feed: feed, scheduler: scheduler)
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
        let clip = scrollView.railClip
        liveScroll = [
            NotificationObservation(center: .default, names: [NSScrollView.willStartLiveScrollNotification], object: scrollView, delivery: .duringPost) {
                clip.liveScroll = true
            },
            NotificationObservation(center: .default, names: [NSScrollView.didEndLiveScrollNotification], object: scrollView, delivery: .duringPost) {
                [weak self] in
                clip.liveScroll = false
                self?.settle()
            },
        ]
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
        guard target != displayed else {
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
                guard case .output(let count, _) = application, let self, count != self.mentionedRooms else {
                    return
                }
                self.mentionedRooms = count
                self.mentionedRoomsChanged(count)
            }
        case .started:
            break
        }
    }

    /// Gives the photo subscriptions back to their source while it is alive.
    private func releasePhotos() {
        if let avatars {
            photoTokens.forEach(avatars.release)
        }
        photoTokens = []
    }

    /// Draws `tile` at the region's contrast.
    private func applyContrast(to tile: RailTileButton) {
        tile.contrast = contrast
    }

    /// Enables `tile`, or disables it and draws it disabled.
    private func applyEnabled(to tile: RailTileButton) {
        tile.isEnabled = isEnabled
        tile.alphaValue = isEnabled ? 1 : RailView.lockedAlpha
    }

    /// One tile per shown space, in order: the monogram at once, the photo when it is decoded.
    private func rebuildTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        releasePhotos()
        tiles = displayed.enumerated().map { index, item in
            let tile = RailTileButton(kind: .space(item.id))
            tile.contrast = contrast
            let title = title(at: index) ?? ""
            tile.show(space: item.id, name: title, label: title, locale: locale)
            if let uri = item.avatar, let avatars {
                let pixels = Int((tile.bounds.width * 2).rounded())
                photoTokens.append(avatars.subscribe(uri, pixels: pixels) { [weak tile] image in tile?.show(photo: image) })
            }
            tile.isChosen = item.id == chosen
            tile.spaceMark = item.mark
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
        revealChosen()
        tilesChanged()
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

/// The space region's geometry (DESIGN.md 3.3.4, C31): 32 pt tiles on a 44 pt pitch, each centred in its pitch, in a
/// region of whole pitches that starts so the first tile sits `railSpaceTop` (half a gap) under the region's top, just
/// under the hairline below Mentions, and ends at least `railSpaceFade` above the region's foot.
nonisolated package enum RailSpaceLayout {
    /// The gap between two tiles.
    package static var gap: CGFloat {
        FabricMetric[.railSpacePitch] - FabricMetric[.railSpaceTile]
    }

    /// The top of the tile at `index` in the region's document.
    package static func tileTop(at index: Int) -> CGFloat {
        CGFloat(index) * FabricMetric[.railSpacePitch] + gap / 2
    }

    /// The region's top and bottom in a space region `columnHeight` tall: from half a gap above the first tile, which
    /// sits `railSpaceTop` under the region's top, down in whole pitches to its foot, never a cut tile.
    package static func region(columnHeight: CGFloat) -> ClosedRange<CGFloat> {
        let pitch = FabricMetric[.railSpacePitch]
        let top = max(FabricMetric[.railSpaceTop] - gap / 2, 0)
        let room = max(columnHeight - top, 0)
        return top...(top + (room / pitch).rounded(.down) * pitch)
    }

    /// The region for tiles `contentHeight` tall: while every tile fits, `region(columnHeight:)`'s whole pitches, ending
    /// after the last tile's half gap; while more follow than fit, the whole column down to its foot just above the +
    /// circle, so the next tile shows cut at that edge (under the bottom fade) and the column reads as scrolling, never
    /// a blank band that looks like the end of the list (the lead's decision of 2026-11-13).
    package static func region(columnHeight: CGFloat, contentHeight: CGFloat) -> ClosedRange<CGFloat> {
        let whole = region(columnHeight: columnHeight)
        guard contentHeight > whole.upperBound - whole.lowerBound else {
            return whole
        }
        return whole.lowerBound...max(columnHeight, whole.lowerBound)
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

    /// The offset a mouse wheel's notch moves the region from `offset` to: one pitch up (`notches` above 0) or down per
    /// notch from the pitch it rests on, within the document.
    package static func stepped(offset: CGFloat, notches: Int, maximum: CGFloat) -> CGFloat {
        let pitch = FabricMetric[.railSpacePitch]
        let resting = settled(offset: offset, maximum: maximum)
        let moved = resting - CGFloat(notches) * pitch
        return settled(offset: min(max(moved, 0), maximum), maximum: maximum)
    }

    /// The offset that shows the tile at `index` whole in a region `visible` tall scrolled to `offset`: the offset itself
    /// when the tile's pitch is in view, else the nearest whole pitch that brings it in.
    package static func revealing(index: Int, offset: CGFloat, visible: CGFloat, maximum: CGFloat) -> CGFloat {
        let pitch = FabricMetric[.railSpacePitch]
        let top = CGFloat(index) * pitch
        let bottom = top + pitch
        if top < offset {
            return settled(offset: top, maximum: maximum)
        }
        if bottom > offset + visible {
            let whole = ((bottom - visible) / pitch).rounded(.up) * pitch
            return min(whole, maximum)
        }
        return settled(offset: offset, maximum: maximum)
    }
}

/// The space region's scroll view: a mouse wheel's notch (a line scroll, with no precise deltas) moves the region one
/// pitch, so it never rests between tiles; a trackpad's or the scroller's scroll goes through AppKit and settles when it
/// ends.
final class RailSpaceScrollView: NSScrollView {
    /// The clip view, which keeps scrolls that are not live on whole pitches.
    let railClip = RailSpaceClipView()

    /// A scroll view over a pitch-keeping clip view.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentView = railClip
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// A line scroll moves whole pitches; a precise scroll is AppKit's.
    override func scrollWheel(with event: NSEvent) {
        guard !event.hasPreciseScrollingDeltas else {
            super.scrollWheel(with: event)
            return
        }
        step(scrollingDeltaY: event.scrollingDeltaY)
    }

    /// Moves the region by the notches a mouse wheel's `scrollingDeltaY` stands for, a pitch each. A notch that moves
    /// nothing up or down (a delta of 0, which a one-line notch reads as under some of the Mac's scroll settings) moves
    /// nothing: handed to AppKit, it began a live scroll that never ended, and every later scroll rested off a whole
    /// tile.
    func step(scrollingDeltaY delta: CGFloat) {
        guard delta != 0, let document = documentView else {
            return
        }
        let clip = contentView
        let maximum = max(document.frame.height - clip.bounds.height, 0)
        let notches = delta > 0 ? max(Int(delta.rounded()), 1) : min(Int(delta.rounded()), -1)
        let target = RailSpaceLayout.stepped(offset: clip.bounds.minY, notches: notches, maximum: maximum)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
        reflectScrolledClipView(clip)
    }
}

/// The space region's clip view: outside a live scroll (a trackpad gesture or the scroller), every scroll it takes,
/// `scrollRectToVisible` for keyboard focus included, lands on a whole pitch.
final class RailSpaceClipView: NSClipView {
    /// Whether a live scroll runs, which follows the fingers freely until it ends.
    var liveScroll = false

    /// The proposed bounds, on a whole pitch unless a live scroll runs.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard !liveScroll, let document = documentView else {
            return bounds
        }
        let maximum = max(document.frame.height - bounds.height, 0)
        bounds.origin.y = RailSpaceLayout.settled(offset: bounds.origin.y, maximum: maximum)
        return bounds
    }
}

/// The space region's document view, flipped so the tiles run down from its top.
private final class RailSpaceDocument: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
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
