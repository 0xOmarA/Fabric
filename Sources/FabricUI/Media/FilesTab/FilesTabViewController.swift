package import AppKit
internal import FabricCore
internal import FabricMedia
package import FabricPresentation

/// The conversation header's Files tab (DESIGN.md 3.13.8, 3.26.4): the conversation's gallery inside the card, in place
/// of the message list. A 44 pt top row holds the "Photos & Videos | Documents" switch, for Photos & Videos the filter
/// button (Photos, Videos, All) and the count; under it a grid of square tiles (Photos & Videos) or 56 pt rows
/// (Documents), newest first, and a footer that says when older messages are being looked through and offers Load
/// More where the search stopped.
///
/// It draws what `GalleryModel` holds (the gallery query, ES 5.1) and asks it to change the kinds listed and to load
/// older media. Opening an item hands the tab's items in their shown order and the item's index to `open`, which the
/// window sends through the same Quick Look path a message's photo group takes. Nothing here sends anything another
/// person can see: the model reads the store and asks for history, and a tile asks the media repository for its
/// thumbnail only while it is on screen (the subscription is given back when the tile is reused or leaves).
///
/// ```swift
/// let tab = FilesTabViewController(model: GalleryModel(context: context, room: room, filter: .photosAndVideos),
///     files: repository, limit: limit, formatter: formatter, clock: time.continuous) { entries, index in ... }
/// pane.showTabContent(tab)
/// ```
package final class FilesTabViewController: NSViewController, NSCollectionViewDelegate {
    /// What the tab shows.
    package let model: GalleryModel
    /// Thumbnails.
    private let files: any MediaFiles
    /// The automatic download limit of a tile's picture.
    private let limit: AutomaticDownloadLimit
    /// Days for the document rows.
    private let formatter: TimeFormatter
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any Clock<Duration>
    /// Opens the tab's items from one of them.
    private let open: ([GalleryEntry], Int) -> Void
    /// The tasks the tab owns (the loading wait).
    private let tasks = ModelTasks()
    /// The shown segment.
    package private(set) var segment = FilesTabSegment.photosAndVideos
    /// The filter of Photos & Videos.
    package private(set) var visualFilter = FilesTabVisualFilter.all
    /// The switch.
    package let segments = NSSegmentedControl()
    /// The filter button of Photos & Videos.
    package let filterButton = NSButton()
    /// The count.
    package let countLabel = NSTextField(labelWithString: "")
    /// The grid or the rows.
    package let grid = FilesCollectionView()
    /// The scroll view around the grid.
    private let scroll = NSScrollView()
    /// The footer's line.
    package let statusLabel = NSTextField(labelWithString: "")
    /// The footer's Load More.
    package let olderButton = NSButton(title: MediaStrings.loadMore, target: nil, action: nil)
    /// The state shown in place of the grid (loading, empty, failed), if any.
    package private(set) var stateView: NSView?
    /// Whether the loading wait has passed while the first read has not ended.
    private var loadingShown = false
    /// The cells' data.
    private var dataSource: NSCollectionViewDiffableDataSource<Int, EventId>?
    /// The entries by event.
    private var entries: [EventId: GalleryEntry] = [:]
    /// The entries in their shown order.
    package private(set) var shownEntries: [GalleryEntry] = []

    /// The top row's height.
    static let topRowHeight: CGFloat = 44
    /// The side insets.
    static let sideInset: CGFloat = 20
    /// The gap between tiles.
    static let gap: CGFloat = 8
    /// The narrowest and widest tile.
    static let tileSides: ClosedRange<CGFloat> = 120...160
    /// A document row's height.
    static let rowHeight: CGFloat = 56
    /// The footer's height when it shows.
    static let footerHeight: CGFloat = 32

    /// A tab over `model`; `files` serves thumbnails (an original only up to `limit`), `formatter` writes the rows'
    /// days, `clock` times the loading wait, and `open` opens the tab's items from the one at an index.
    package init(
        model: GalleryModel, files: any MediaFiles, limit: AutomaticDownloadLimit = AutomaticDownloadLimit(), formatter: TimeFormatter,
        clock: any Clock<Duration>, open: @escaping ([GalleryEntry], Int) -> Void
    ) {
        self.model = model
        self.files = files
        self.limit = limit
        self.formatter = formatter
        self.clock = clock
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Builds the top row, the grid and the footer.
    override package func loadView() {
        let root = FilesTabView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        root.owner = self
        root.setAccessibilityElement(false)
        segments.segmentCount = FilesTabSegment.allCases.count
        for (index, segment) in FilesTabSegment.allCases.enumerated() {
            segments.setLabel(segment.label, forSegment: index)
        }
        segments.trackingMode = .selectOne
        segments.controlSize = .small
        segments.selectedSegment = 0
        segments.target = self
        segments.action = #selector(segmentChanged)
        // The choices read as radio buttons of the group VoiceOver names "File Types", each with its label and selection.
        segments.setVoiceOverLabel(MediaStrings.fileKinds)
        filterButton.isBordered = false
        filterButton.bezelStyle = .regularSquare
        filterButton.imagePosition = .imageOnly
        filterButton.target = self
        filterButton.action = #selector(showFilterMenu)
        filterButton.toolTip = MediaStrings.filter
        filterButton.setVoiceOverLabel(MediaStrings.filter)
        countLabel.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        countLabel.textColor = FabricColor.color(.metaText)
        countLabel.alignment = .right
        statusLabel.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
        statusLabel.textColor = FabricColor.color(.metaText)
        olderButton.bezelStyle = .push
        olderButton.controlSize = .small
        olderButton.target = self
        olderButton.action = #selector(loadOlder)
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = Self.gap
        layout.minimumLineSpacing = Self.gap
        layout.sectionInset = NSEdgeInsets(top: 0, left: Self.sideInset, bottom: Self.gap, right: Self.sideInset)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.delegate = self
        grid.backgroundColors = [.clear]
        grid.register(FilesTileItem.self, forItemWithIdentifier: FilesTileItem.identifier)
        grid.register(FilesDocumentItem.self, forItemWithIdentifier: FilesDocumentItem.identifier)
        grid.onOpenSelection = { [weak self] in self?.openSelection() }
        grid.setAccessibilityLabel(MediaStrings.filesTab)
        dataSource = NSCollectionViewDiffableDataSource(collectionView: grid) { [weak self] collection, indexPath, id in
            self?.item(in: collection, at: indexPath, for: id) ?? NSCollectionViewItem()
        }
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        for subview in [segments, filterButton, countLabel, scroll, statusLabel, olderButton] as [NSView] {
            root.addSubview(subview)
        }
        view = root
        model.onUpdate = { [weak self] in self?.redraw() }
        refreshFilterButton()
        redraw()
        scheduleLoadingState()
    }

    /// Places the top row, the grid and the footer, and sizes the tiles for the width.
    func layoutParts(in bounds: CGRect) {
        let top = Self.topRowHeight
        segments.sizeToFit()
        segments.frame.origin = CGPoint(x: Self.sideInset, y: (top - segments.frame.height) / 2)
        filterButton.frame = CGRect(x: segments.frame.maxX + 8, y: (top - 24) / 2, width: 24, height: 24)
        let countX = filterButton.isHidden ? segments.frame.maxX + 8 : filterButton.frame.maxX + 8
        countLabel.frame = CGRect(x: countX, y: (top - 16) / 2, width: max(bounds.width - countX - Self.sideInset, 0), height: 16)
        let footer = statusLabel.stringValue.isEmpty && olderButton.isHidden ? 0 : Self.footerHeight
        let body = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top - footer, 0))
        scroll.frame = body
        stateView?.frame = body
        olderButton.sizeToFit()
        olderButton.frame.origin = CGPoint(x: max(bounds.width - Self.sideInset - olderButton.frame.width, 0), y: body.maxY + (footer - olderButton.frame.height) / 2)
        statusLabel.frame = CGRect(x: Self.sideInset, y: body.maxY + (footer - 16) / 2, width: max(olderButton.frame.minX - Self.sideInset - 8, 0), height: 16)
        sizeItems(width: body.width)
    }

    /// The tiles' side for a grid `width` wide: as many columns as fit at 120 to 160 pt with 8 pt gaps.
    package static func tileSide(width: CGFloat) -> CGFloat {
        let available = max(width - 2 * sideInset, tileSides.lowerBound)
        var columns = max(Int(((available + gap) / (tileSides.upperBound + gap)).rounded(.up)), 1)
        var side = (available - gap * CGFloat(columns - 1)) / CGFloat(columns)
        while side < tileSides.lowerBound, columns > 1 {
            columns -= 1
            side = (available - gap * CGFloat(columns - 1)) / CGFloat(columns)
        }
        return min(side.rounded(.down), tileSides.upperBound)
    }

    /// Sizes the items for the segment and `width`.
    private func sizeItems(width: CGFloat) {
        guard let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else {
            return
        }
        let size: NSSize
        switch segment {
        case .photosAndVideos:
            let side = Self.tileSide(width: width)
            size = NSSize(width: side, height: side)
            layout.minimumLineSpacing = Self.gap
        case .documents:
            size = NSSize(width: max(width - 2 * Self.sideInset, 1), height: Self.rowHeight)
            layout.minimumLineSpacing = 0
        }
        if layout.itemSize != size {
            layout.itemSize = size
        }
    }

    /// Makes the cell of `id`.
    private func item(in collection: NSCollectionView, at indexPath: IndexPath, for id: EventId) -> NSCollectionViewItem {
        guard let entry = entries[id] else {
            return NSCollectionViewItem()
        }
        switch segment {
        case .photosAndVideos:
            let item = collection.makeItem(withIdentifier: FilesTileItem.identifier, for: indexPath)
            (item as? FilesTileItem)?.configure(entry, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            return item
        case .documents:
            let item = collection.makeItem(withIdentifier: FilesDocumentItem.identifier, for: indexPath)
            let day = TimeFormatter.date(of: entry.timestamp).formatted(
                Date.FormatStyle(locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone).month(.abbreviated).day())
            (item as? FilesDocumentItem)?.configure(entry, day: day, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            return item
        }
    }

    /// Draws the model's content: the items, the count, the footer and the state.
    private func redraw() {
        let content = model.content
        shownEntries = content.entries
        entries = Dictionary(content.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var snapshot = NSDiffableDataSourceSnapshot<Int, EventId>()
        snapshot.appendSections([0])
        snapshot.appendItems(content.entries.map(\.id))
        dataSource?.apply(snapshot, animatingDifferences: false)
        countLabel.stringValue = count(content)
        let footer = FilesTabFooter(content: content, backward: model.backward)
        statusLabel.stringValue = footer.text
        olderButton.isHidden = !footer.offersOlder
        showState(FilesTabState(content: content, footer: footer, loadingShown: loadingShown))
        view.needsLayout = true
    }

    /// The count line, empty until the first read ends.
    private func count(_ content: GalleryContent) -> String {
        guard case .loaded = content else {
            if case .failedKeeping = content {
                return countText(content.entries.count)
            }
            return ""
        }
        return countText(content.entries.count)
    }

    /// The count of `count` items in the shown segment and filter.
    private func countText(_ count: Int) -> String {
        switch (segment, visualFilter) {
        case (.documents, _): MediaStrings.documentCount(count)
        case (.photosAndVideos, .photos): MediaStrings.photoCount(count)
        case (.photosAndVideos, .videos): MediaStrings.videoCount(count)
        case (.photosAndVideos, .all): MediaStrings.itemCount(count)
        }
    }

    /// Shows `state` in place of the grid.
    private func showState(_ state: FilesTabState) {
        stateView?.removeFromSuperview()
        stateView = nil
        let appearance = DesignAppearance(view.effectiveAppearance)
        let shown: NSView?
        switch state {
        case .grid:
            shown = nil
        case .waiting:
            shown = NSView()
        case .loading:
            shown = SkeletonView(shapes: skeletonShapes(), surface: .card, frame: scroll.frame)
        case .empty:
            shown =
                switch segment {
                case .photosAndVideos: TextStateView(title: MediaStrings.noPhotos, body: MediaStrings.noPhotosBody, appearance: appearance)
                case .documents: TextStateView(title: MediaStrings.noDocuments, body: MediaStrings.noDocumentsBody, appearance: appearance)
                }
        case .failed:
            let retry = StateAction(title: MediaStrings.tryAgain) { [weak self] in self?.model.refresh() }
            shown = TextStateView(title: MediaStrings.filesReadFailed, body: MediaStrings.filesReadFailedBody, actions: [retry], appearance: appearance)
        }
        scroll.isHidden = shown != nil
        if let shown {
            view.addSubview(shown)
            stateView = shown
        }
    }

    /// The skeleton's shapes for the segment: two rows of tiles, or four document rows.
    private func skeletonShapes() -> [SkeletonShape] {
        switch segment {
        case .photosAndVideos:
            let side = Self.tileSide(width: scroll.frame.width)
            let columns = max(Int((scroll.frame.width - 2 * Self.sideInset + Self.gap) / (side + Self.gap)), 1)
            return (0..<(2 * columns)).map { index in
                .block(origin: CGPoint(x: Self.sideInset + CGFloat(index % columns) * (side + Self.gap), y: CGFloat(index / columns) * (side + Self.gap)), side: side)
            }
        case .documents:
            return (0..<4).flatMap { index -> [SkeletonShape] in
                let top = CGFloat(index) * Self.rowHeight + 10
                return [
                    .block(origin: CGPoint(x: Self.sideInset, y: top), side: 36), .bar(origin: CGPoint(x: Self.sideInset + 48, y: top + 6), width: 210),
                    .bar(origin: CGPoint(x: Self.sideInset + 48, y: top + 22), width: 140),
                ]
            }
        }
    }

    /// Shows skeletons once the loading wait passed without the first read ending (C38: nothing for 150 ms).
    private func scheduleLoadingState() {
        let clock = clock
        tasks.spawn { [weak self] in
            try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))
            self?.loadingWaitPassed()
        }
    }

    /// Records the loading wait's end and redraws.
    private func loadingWaitPassed() {
        loadingShown = true
        redraw()
    }

    /// Switches between Photos & Videos and Documents.
    @objc private func segmentChanged() {
        let all = FilesTabSegment.allCases
        guard all.indices.contains(segments.selectedSegment) else {
            return
        }
        choose(all[segments.selectedSegment])
    }

    /// Shows `segment` (tests and the switch).
    package func choose(_ segment: FilesTabSegment) {
        guard segment != self.segment else {
            return
        }
        self.segment = segment
        segments.selectedSegment = FilesTabSegment.allCases.firstIndex(of: segment) ?? 0
        refreshFilterButton()
        applyFilter()
    }

    /// Shows `filter` in Photos & Videos (tests and the menu).
    package func choose(_ filter: FilesTabVisualFilter) {
        visualFilter = filter
        refreshFilterButton()
        applyFilter()
    }

    /// Asks the model for the kinds of the segment and the filter.
    private func applyFilter() {
        let filter: GalleryFilter =
            switch (segment, visualFilter) {
            case (.documents, _): .documents
            case (.photosAndVideos, .photos): .images
            case (.photosAndVideos, .videos): .videos
            case (.photosAndVideos, .all): .photosAndVideos
            }
        sizeItems(width: scroll.frame.width)
        grid.collectionViewLayout?.invalidateLayout()
        model.setFilter(filter)
        redraw()
    }

    /// Draws the filter button: hidden in Documents, filled with `accent` while a filter is on.
    private func refreshFilterButton() {
        filterButton.isHidden = segment != .photosAndVideos
        let on = visualFilter != .all
        let symbol: SymbolName = on ? .line3HorizontalDecreaseCircleFill : .line3HorizontalDecrease
        filterButton.image = FabricSymbol.image(SymbolUse(symbol, 14))
        filterButton.contentTintColor = on ? FabricColor.color(.accent) : FabricColor.color(.metaText)
        filterButton.setAccessibilityValue(visualFilter.label)
        view.needsLayout = true
    }

    /// The filter button's menu: Photos, Videos, All, the shown one checked.
    package var filterMenu: NSMenu {
        let menu = NSMenu()
        for filter in FilesTabVisualFilter.allCases {
            let item = NSMenuItem(title: filter.label, action: #selector(filterChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = FilesTabVisualFilter.allCases.firstIndex(of: filter)
            item.state = filter == visualFilter ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Pops the filter menu under the button.
    @objc private func showFilterMenu() {
        filterMenu.popUp(positioning: nil, at: CGPoint(x: 0, y: filterButton.bounds.maxY + 4), in: filterButton)
    }

    /// Takes the menu's choice.
    @objc func filterChosen(_ item: NSMenuItem) {
        guard let index = item.representedObject as? Int, FilesTabVisualFilter.allCases.indices.contains(index) else {
            return
        }
        choose(FilesTabVisualFilter.allCases[index])
    }

    /// Asks the model to look through older messages.
    @objc private func loadOlder() {
        model.loadOlder()
    }

    /// Opens the selected item.
    private func openSelection() {
        guard let index = grid.selectionIndexPaths.first?.item, shownEntries.indices.contains(index) else {
            return
        }
        open(shownEntries, index)
    }

    /// Opens the tab's items from `entry`.
    private func open(_ entry: GalleryEntry) {
        guard let index = shownEntries.firstIndex(where: { $0.id == entry.id }) else {
            return
        }
        open(shownEntries, index)
    }

    /// Gives a thumbnail subscription back as soon as its item leaves the screen.
    package func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        (item as? FilesThumbnailItem)?.stopThumbnail()
    }

    /// The items whose thumbnail subscription runs (tests).
    package var subscribingItems: Int {
        grid.visibleItems().compactMap { $0 as? FilesThumbnailItem }.filter(\.subscribing).count
    }

    /// The item at `index` opened as a double click does (tests).
    package func openItem(at index: Int) {
        guard shownEntries.indices.contains(index) else {
            return
        }
        open(shownEntries, index)
    }
}

/// The two segments of the Files tab.
package enum FilesTabSegment: Sendable, CaseIterable {
    /// Photos and videos in a grid.
    case photosAndVideos
    /// Documents and audio in rows.
    case documents

    /// The segment's label.
    var label: String {
        switch self {
        case .photosAndVideos: MediaStrings.photosAndVideos
        case .documents: MediaStrings.documents
        }
    }
}

/// The filter of Photos & Videos, in its menu's order.
package enum FilesTabVisualFilter: Sendable, CaseIterable {
    /// Photos only.
    case photos
    /// Videos only.
    case videos
    /// Both.
    case all

    /// The menu item's title.
    var label: String {
        switch self {
        case .photos: MediaStrings.filterPhotos
        case .videos: MediaStrings.filterVisualVideos
        case .all: MediaStrings.filterVisualAll
        }
    }
}

/// What the footer says and whether it offers Load More, from what the model holds.
struct FilesTabFooter {
    /// The line.
    let text: String
    /// Whether Load More shows.
    let offersOlder: Bool
    /// Whether older messages may still hold items (the search has not reached the start).
    let moreMayCome: Bool

    /// The footer of `content` while the backward request is `backward`.
    init(content: GalleryContent, backward: PaginationActivity) {
        switch content {
        case .loading, .failed:
            (text, offersOlder, moreMayCome) = ("", false, true)
        case .loaded(let output, _), .failedKeeping(let output, _, _):
            switch (backward, output.older) {
            case (.loading, _): (text, offersOlder, moreMayCome) = (MediaStrings.loadingHistory, false, true)
            case (.unavailable, _): (text, offersOlder, moreMayCome) = (MediaStrings.historyUnavailable, true, false)
            case (.failing, _): (text, offersOlder, moreMayCome) = (MediaStrings.readFailed, true, false)
            case (.idle, .gap): (text, offersOlder, moreMayCome) = (MediaStrings.loadingHistory, true, true)
            case (.idle, .stored): (text, offersOlder, moreMayCome) = ("", true, false)
            case (.idle, .boundary), (.idle, .nothingStored): (text, offersOlder, moreMayCome) = ("", false, false)
            }
        }
    }
}

/// What the tab shows in place of its grid.
enum FilesTabState: Equatable {
    /// The grid.
    case grid
    /// Nothing yet: the first read has not ended and the loading wait has not passed.
    case waiting
    /// Skeletons.
    case loading
    /// The segment's empty state.
    case empty
    /// The first read failed.
    case failed

    /// The state of `content` with `footer`; `loadingShown` once the loading wait has passed.
    init(content: GalleryContent, footer: FilesTabFooter, loadingShown: Bool) {
        switch content {
        case .loading: self = loadingShown ? .loading : .waiting
        case .failed: self = .failed
        case .loaded, .failedKeeping: self = content.entries.isEmpty && !footer.moreMayCome && !footer.offersOlder ? .empty : .grid
        }
    }
}

/// The tab's root view: top-left coordinates, and the controller places the parts.
private final class FilesTabView: NSView {
    /// The controller.
    weak var owner: FilesTabViewController?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Places the parts.
    override func layout() {
        super.layout()
        owner?.layoutParts(in: bounds)
    }
}

/// The grid, which opens the selected item on Return and Space.
package final class FilesCollectionView: NSCollectionView {
    /// Called for Return and Space.
    var onOpenSelection: () -> Void = {}

    /// Opens the selection on Return or Space; every other key goes up the responder chain.
    override package func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case Self.returnKey, Self.spaceKey: onOpenSelection()
        default: super.keyDown(with: event)
        }
    }

    /// The key code of Return.
    private static let returnKey: UInt16 = 36
    /// The key code of Space.
    private static let spaceKey: UInt16 = 49
}
