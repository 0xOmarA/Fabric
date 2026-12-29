package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricMedia
package import FabricPresentation
package import FabricRuntime
package import FabricRichText
internal import FabricStrings
internal import FabricTextLayout

/// A per-visit location in Files & links. The next visit resolves these identifiers
/// against the live gallery and never keeps a document, thumbnail or controller.
nonisolated package struct FilesTabPlace: Hashable, Sendable {
    package let room: RoomId
    package let depth: GalleryDepth
    fileprivate let segment: FilesTabSegment
    fileprivate let filter: FilesTabVisualFilter
    fileprivate let query: String
    fileprivate let editing: NSRange?
    fileprivate let selected: FilesTabRowID?
    fileprivate let anchor: FilesTabRowID?
    fileprivate let offset: CGFloat
    fileprivate let scrollY: CGFloat
}

/// The conversation's Files & links tab. Search applies to the chosen category. All gives documents
/// and links room below the recent photos. A picture-only result can use the whole grid.
///
/// It draws what `GalleryModel` holds (the gallery query, ES 5.1) and asks it to change the kinds listed and to load
/// older media. Opening an item hands the tab's items in their shown order and the item's index to `actions.open`, which
/// the window sends through the same Quick Look path a message's photo group takes. The hovered item, or the selected
/// one while the grid holds the keyboard focus, shows a bar (Save…, Forward…, Show in Conversation, ⋯); ⋯, a secondary
/// click and VoiceOver's actions offer the item's menu (`FilesMenuAction`), each action only where it can be done. Nothing here sends anything another
/// person can see: the model reads the store and asks for history, and a tile asks the media repository for its
/// thumbnail only while it is on screen (the subscription is given back when the tile is reused or leaves).
///
/// ```swift
/// let tab = FilesTabViewController(model: GalleryModel(context: context, room: room, filter: .all),
///     files: repository, limit: limit, formatter: formatter, today: today, clock: clock, actions: actions)
/// pane.showTabContent(tab)
/// ```
package final class FilesTabViewController: ProgrammaticViewController, NSCollectionViewDelegateFlowLayout, NSSearchFieldDelegate, TabContentWait {
    package let model: GalleryModel
    /// Thumbnails.
    private let files: any MediaFiles
    /// Originals in progress elsewhere in this account.
    private let originals: OriginalMediaActivity?
    /// The automatic download limit of a tile's picture.
    private let limit: AutomaticDownloadLimit
    /// File dates use the same day and time zone as the transcript.
    private let formatter: TimeFormatter
    private let today: any TranscriptDayReading
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any InstantClock
    /// What the items' actions do in the window.
    private let actions: FilesTabActions
    /// The grid's hover: the one item, or the one action of its bar, under the pointer.
    package let hover = HoverTracker<FilesHoverTarget>()
    /// The pointing hand while the hover is on an item.
    package let pointerCursor = PointerCursor()
    /// Follows the clip view's scrolling, to decide the hover again under a resting pointer.
    private var scrolling: NotificationObservation?
    /// The tasks the tab owns (the loading wait).
    private let tasks = ModelTasks()
    package private(set) var segment = FilesTabSegment.all
    /// The filter of Photos & Videos.
    package private(set) var visualFilter = FilesTabVisualFilter.all
    /// The search field, which narrows the shown files by name.
    package let searchField = FilesTabViewController.makeSearchField()
    /// The words typed into the search field.
    private var query = ""
    private var lastSelection: NSRange?
    private var returning: FilesTabPlace?
    private var drawnFilter: GalleryFilter?
    /// The pills, one per segment in their order.
    package let pills: [FilterPill] = FilesTabSegment.allCases.map { segment in
        FilterPill(title: segment.label, font: FabricFont.font(size: 13, weight: .bold, design: .standard)) { native, chosen in
            let appearance = DesignAppearance(native)
            return FilterPillColours(
                fill: FabricColor.resolved(chosen ? .filterPillOnFill : .filterPillFill, in: appearance).color,
                edge: FabricColor.resolved(chosen ? .filterPillOnFill : .filterPillEdge, in: appearance).color,
                ink: FabricColor.resolved(chosen ? .filterPillOnInk : .filterPillInk, in: appearance).color)
        }
    }
    /// The pills' pointing hands, kept with them.
    private let pillHands = FilesTabSegment.allCases.map { _ in PointerHand() }
    /// The filter select of Photos & Videos, where Slack puts its sort.
    package private(set) lazy var filterButton = makeFilterSelect()
    /// The grid or the rows.
    package let grid = FilesCollectionView()
    /// The scroll view around the grid.
    private let scroll = NSScrollView()
    /// The grid as VoiceOver reads it: a group named "Files" around the scroll view, whose items are every entry of the
    /// tab.
    package let gridArea = FileEntryAccessibilityGroup(name: MediaStrings.filesTab)
    /// The footer's line.
    package let statusLabel = FilesTabControls.label()
    /// The footer's Load More.
    package let olderButton = FilesTabControls.action(titled: MediaStrings.loadMore)
    /// The command is also available from the empty state's central action.
    private var canLoadOlder = false
    /// The state shown in place of the grid (loading, empty, failed), if any.
    package var stateView: NSView? { (viewIfLoaded as? FilesTabSurface)?.stateView }
    /// Every segment shares the same older-history action until the scan advances.
    private var earlierRows: Int?
    /// Whether the loading wait has passed while the first read has not ended.
    private var loadingShown = false
    /// Whether the tab shows nothing yet: no read ended and the loading wait has not passed (`TabContentWait`).
    package private(set) var showsNothingYet = true
    /// Called each time the tab may have stopped showing nothing (`TabContentWait`).
    package var mayShowSomething: (() -> Void)?
    private var dataSource: NSCollectionViewDiffableDataSource<Int, FilesTabRowID>?
    private var entries: [EventId: MediaItem] = [:]
    /// A local filter can remove and reinsert a tile before the next frame. Its image can be
    /// used in that frame if still resident, without extending the lifetime of decoded media.
    private struct Preview {
        weak var image: CGImage?
    }
    private var previews: [EventId: Preview] = [:]
    /// The entries in their shown order.
    package private(set) var shownEntries: [MediaItem] = []
    /// A picture opened here follows this tab's live, filtered gallery.
    private weak var viewer: MediaViewer?
    /// The shown entries by section: the All view's photos and videos, then its files; one section otherwise.
    private var sections: [[MediaItem]] = [[]]
    /// Only the first row of photos is shown alongside other kinds of results.
    private var morePhotos = false
    /// The links appended after the media sections.
    private var links: [GalleryLink] = []
    /// The stand-ins VoiceOver reaches for the entries the grid has not loaded, by event (`FilesItemElement`).
    private var standIns: [EventId: FilesItemElement] = [:]
    /// Retains link elements while their rows are listed so assistive clients can address them.
    private var linkStandIns: [GalleryLink: FilesLinkElement] = [:]

    /// The last visual layout before a resize.
    private var lastGrid: FileGridGeometry?
    static let sideInset = FileEntryMetrics.tabInset
    static let rowHeight = FileEntryMetrics.documentHeight

    /// A tab over `model`; `files` serves thumbnails (an original only up to `limit`), `formatter` writes the rows'
    /// days, `clock` times the loading wait, and `actions` does what the items ask in the window.
    package init(
        model: GalleryModel, files: any MediaFiles, limit: AutomaticDownloadLimit = AutomaticDownloadLimit(), formatter: TimeFormatter,
        today: any TranscriptDayReading, clock: any InstantClock, actions: FilesTabActions, originals: OriginalMediaActivity? = nil,
        returning: FilesTabPlace? = nil
    ) {
        self.model = model
        self.files = files
        self.limit = limit
        self.formatter = formatter
        self.today = today
        self.clock = clock
        self.actions = actions
        self.originals = originals
        super.init()
        if let returning, returning.room == model.room {
            self.returning = returning
            segment = returning.segment
            visualFilter = returning.filter
            query = returning.query
            lastSelection = returning.editing
            searchField.stringValue = query
            model.setFilter(currentFilter)
        }
    }

    package func readingPlace() -> FilesTabPlace {
        if let returning { return returning }
        let visible = scroll.contentView.bounds
        let pointed = hover.current.flatMap { loaded($0.event) }
        let first = pointed ?? grid.visibleItems().filter { $0.view.frame.intersects(visible) }.min {
            let a = $0.view.frame
            let b = $1.view.frame
            return a.minY == b.minY ? a.minX < b.minX : a.minY < b.minY
        }
        let anchor = first.flatMap { grid.indexPath(for: $0) }.flatMap { dataSource?.itemIdentifier(for: $0) }
        return FilesTabPlace(
            room: model.room, depth: model.depth, segment: segment, filter: visualFilter, query: query,
            editing: searchField.currentEditor()?.selectedRange ?? lastSelection,
            selected: grid.selectionIndexPaths.first.flatMap { dataSource?.itemIdentifier(for: $0) }, anchor: anchor,
            offset: visible.minY - (first?.view.frame.minY ?? 0), scrollY: visible.minY)
    }

    /// A cold sidebar jump takes focus before it can show the incoming room.
    /// Remember the caret until the user actually starts navigating the grid.
    package func controlTextDidEndEditing(_ notification: Notification) {
        let editor = notification.userInfo?["NSFieldEditor"] as? NSText
        lastSelection = !query.isEmpty && editor?.string == query ? editor?.selectedRange : nil
    }

    /// Restore the native editor when the tab takes focus. Waiting for the grid's
    /// layout would send the first keystroke after Back into the collection.
    package func resumeEditing(in window: NSWindow) -> Bool {
        guard let range = lastSelection, window.makeFirstResponder(searchField) else { return false }
        searchField.currentEditor()?.selectedRange = range
        return true
    }

    /// A fresh visit takes typing immediately. Back can instead resume a selected result.
    package var initialFocus: NSView {
        if returning?.selected != nil || !grid.selectionIndexPaths.isEmpty { return grid }
        return searchField
    }

    /// Let the first actual listing establish the grid's size before applying the scroll offset.
    override package func viewDidLayout() {
        super.viewDidLayout()
        guard let place = returning, !showsNothingYet, !view.isHiddenOrHasHiddenAncestor,
            FormKit.window(of: view) != nil, scroll.bounds.width > 0 else { return }
        if case .loading = model.content { return }
        returning = nil
        grid.layoutSubtreeIfNeeded()
        restoreOffset(place)
        focusMoved()
    }

    private func restoreOffset(_ place: FilesTabPlace) {
        var target = scroll.contentView.bounds
        target.origin.y = place.scrollY
        if let id = place.anchor, let path = dataSource?.indexPath(for: id),
            let frame = grid.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame {
            target.origin.y = frame.minY + place.offset
        }
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        grid.layoutSubtreeIfNeeded()
        if let selected = place.selected, let path = dataSource?.indexPath(for: selected) {
            grid.selectionIndexPaths = [path]
        }
    }

    /// Builds the top row, the grid and the footer.
    override package func loadView() {
        let root = FilesTabSurface(search: searchField, pills: pills, select: filterButton, body: gridArea,
                                   status: statusLabel, action: olderButton) { appearance in
            FabricColor.resolved(.tabField, in: DesignAppearance(appearance)).color
        }
        root.contentResized = { [weak self] width in self?.sizeItems(width: width) }
        for ((pill, segment), hand) in zip(zip(pills, FilesTabSegment.allCases), pillHands) {
            pill.isChosen = segment == self.segment
            pill.target = self
            pill.action = #selector(pillPressed(_:))
            KeyStopButton.installShellInput(on: pill, pointerHand: hand)
        }
        searchField.target = self
        searchField.delegate = self
        searchField.action = #selector(searchChanged)
        statusLabel.font = FabricFont.font(size: FileEntryMetrics.tabMetaType, weight: .regular, design: .standard)
        statusLabel.textColor = FabricColor.color(.metaText)
        olderButton.bezelStyle = .push
        olderButton.controlSize = .small
        olderButton.target = self
        olderButton.action = #selector(loadOlder)
        grid.collectionViewLayout = FilesCollectionView.flowLayout()
        grid.setAccessibilityIdentifier("fabric.files.grid")
        grid.isSelectable = true
        grid.delegate = self
        grid.backgroundColors = [.clear]
        grid.register(FilesTileItem.self, forItemWithIdentifier: FilesTileItem.identifier)
        grid.register(FilesDocumentItem.self, forItemWithIdentifier: FilesDocumentItem.identifier)
        grid.register(FilesLinkItem.self, forItemWithIdentifier: FilesLinkItem.identifier)
        grid.register(FilesSectionHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: FilesSectionHeader.identifier)
        // Files are dragged out to other apps as copies (DESIGN.md 3.26.3); nothing is dropped inside the grid.
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask([], forLocal: true)
        grid.focusActions = { [weak self] in
            guard let self, let path = grid.selectionIndexPaths.first,
                  let item = grid.item(at: path) as? FilesThumbnailItem, item.showsBar else { return false }
            hover.pauseUntilPointerMoves()
            showBars()
            guard let button = item.bar.buttons.first(where: { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }),
                  let window = FormKit.window(of: grid) else { return false }
            return window.makeFirstResponder(button)
        }
        grid.onOpenSelection = { [weak self] in self?.openSelection() }
        grid.returnToQuery = { [weak self] in
            guard let self, !query.isEmpty, let window = FormKit.window(of: grid) else { return false }
            return window.makeFirstResponder(searchField)
        }
        grid.typeToSearch = { [weak self] event in
            guard let self, TypingForward.isTyping(event), let window = FormKit.window(of: grid),
                  window.firstResponder === grid, window.makeFirstResponder(searchField),
                  let editor = searchField.currentEditor() as? NSTextView else { return false }
            editor.selectAll(nil)
            editor.keyDown(with: event)
            return true
        }
        grid.onFocus = { [weak self] focused in self?.showFocus(focused) }
        gridArea.itemElements = { [weak self] in self?.itemElements() ?? [] }
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.changed = { [weak self] _, _ in self?.showHover() }
        // The area is the group VoiceOver reads; the scroll view and the collection view would only hand an outside client
        // AppKit's own section of the loaded items, so they stand aside and their items read as the area's.
        scroll.setAccessibilityElement(false)
        grid.setAccessibilityElement(false)
        dataSource = NSCollectionViewDiffableDataSource(collectionView: grid) { [weak self] collection, indexPath, id in
            guard let self else { return NSCollectionViewItem() }
            switch id {
            case .file(let event): return self.item(in: collection, at: indexPath, for: event)
            case .link(let link):
                let item = collection.makeItem(withIdentifier: FilesLinkItem.identifier, for: indexPath)
                (item as? FilesLinkItem)?.show(link) { [weak self] in self?.actions.openURL(link.url) }
                return item
            }
        }
        dataSource?.supplementaryViewProvider = { [weak self] collection, kind, indexPath in
            let header = collection.makeSupplementaryView(ofKind: kind, withIdentifier: FilesSectionHeader.identifier, for: indexPath) as? FilesSectionHeader
            if let header { self?.configureHeader(header, section: indexPath.section) }
            return header
        }
        scroll.documentView = grid
        SlackScroller.install(in: scroll)
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            guard let self else { return }
            hover.recompute()
        }
        scroll.frame = gridArea.bounds
        scroll.autoresizingMask = [.width, .height]
        gridArea.addSubview(scroll)
        hover.install(on: scroll)
        view = root
        followOriginals()
        model.onUpdate = { [weak self] in self?.redraw(live: true) }
        refreshFilterButton()
        redraw()
        scheduleLoadingState()
    }

    /// The tiles' side for the offered grid width.
    package static func tileSide(width: CGFloat) -> CGFloat {
        FileGridGeometry(width: width).side
    }

    /// Sizes the items and keeps the leading tile in place when a resize adds or removes a column.
    private func sizeItems(width: CGFloat) {
        guard let layout = grid.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let prior = lastGrid
        let visual = segment == .documents ? nil : FileGridGeometry(width: width)
        lastGrid = visual
        if segment == .all, visual?.columns != prior?.columns {
            tasks.onNextTurn { [weak self] in self?.redraw() }
        }
        let size = visual.map { CGSize(width: $0.side, height: $0.height) }
            ?? CGSize(width: max(width - 2 * Self.sideInset, 1), height: Self.rowHeight)
        guard layout.itemSize != size || prior != visual else { return }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        let target = if let visual, let prior {
            visual.offset(keeping: origin.y, from: prior, itemCount: shownEntries.count)
        } else { origin.y }
        let restoreAnchor = {
            guard target != origin.y else { return }
            self.grid.layoutSubtreeIfNeeded()
            let nextBounds = CGRect(origin: CGPoint(x: origin.x, y: target), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(nextBounds).origin)
            self.scroll.reflectScrolledClipView(clip)
        }
        grid.reflow(itemSize: size, restoreAnchor: restoreAnchor)
    }

    /// Makes the cell of `id`.
    private func item(in collection: NSCollectionView, at indexPath: IndexPath, for id: EventId) -> NSCollectionViewItem {
        guard let entry = entries[id] else {
            return NSCollectionViewItem()
        }
        let stamp = entry.header.timestamp
        let when: String
        if case .known(let current) = today.today() {
            when = (try? formatter.dayStamp(of: stamp)) == current
                ? formatter.time(of: stamp) : formatter.moment(of: stamp, inTheYearOf: current)
        } else {
            when = formatter.moment(of: stamp)
        }
        let detail = MediaStrings.documentLine(sender: entry.header.senderLabel.userText.revealForDisplay(), day: when)
        if Self.isVisual(entry) {
            let item = collection.makeItem(withIdentifier: FilesTileItem.identifier, for: indexPath)
            (item as? FilesTileItem)?.configure(entry, detail: detail, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            prepare(item, for: entry)
            return item
        } else {
            let item = collection.makeItem(withIdentifier: FilesDocumentItem.identifier, for: indexPath)
            let size = entry.documentSize
            let metadata = size.isEmpty ? detail : detail + " · " + size
            (item as? FilesDocumentItem)?.configure(entry, detail: metadata, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            prepare(item, for: entry)
            return item
        }
    }

    private func matchingEntries(_ entries: [MediaItem]) -> [MediaItem] {
        // The live read can still hold the preceding segment.
        let filter = currentFilter
        let eligible = filter == .all ? entries : entries.filter { filter.admits($0.kind) }
        return Self.matching(eligible, query: query)
    }

    /// Draws the model's content: the items, the count, the footer and the state.
    private func redraw(live: Bool = false) {
        let content = model.content
        let pointed = hover.current?.event
        let keep = live && returning == nil && drawnFilter == currentFilter && !scroll.isHidden
            && (pointed != nil || scroll.contentView.bounds.minY > 0)
        let position = keep ? readingPlace() : nil
        drawnFilter = currentFilter
        let selected = grid.selectionIndexPaths.first.flatMap { dataSource?.itemIdentifier(for: $0) }
        let listed = matchingEntries(content.entries)
        let words = query.split(whereSeparator: \.isWhitespace)
        links = segment == .all || segment == .links ? content.links.filter { link in
            words.allSatisfy { link.url.rawValue.localizedStandardContains(String($0)) }
        } : []
        if segment == .all {
            let photos = listed.filter(Self.isVisual)
            let documents = listed.filter { !Self.isVisual($0) }
            let columns = FileGridGeometry(width: scroll.frame.width).columns
            morePhotos = photos.count > columns && (!documents.isEmpty || !links.isEmpty)
            sections = [morePhotos ? Array(photos.prefix(columns)) : photos, documents]
        } else {
            sections = segment == .links ? [] : [listed]
            morePhotos = false
        }
        let listedLinks = Set(links)
        linkStandIns = linkStandIns.filter { listedLinks.contains($0.key) }
        shownEntries = sections.flatMap { $0 }
        let current = Dictionary(content.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for case let item as FilesThumbnailItem in grid.visibleItems() {
            if let entry = item.entry, let image = item.drawnThumbnail, entry == entries[entry.id] {
                previews[entry.id] = Preview(image: image)
            }
        }
        previews = previews.filter { id, preview in preview.image != nil && current[id] != nil && current[id] == entries[id] }
        entries = current
        standIns = standIns.filter { id, element in entries[id] == element.entry }
        var snapshot = NSDiffableDataSourceSnapshot<Int, FilesTabRowID>()
        snapshot.appendSections(Array(sections.indices))
        for (index, section) in sections.enumerated() {
            snapshot.appendItems(section.map { .file($0.id) }, toSection: index)
        }
        if !links.isEmpty {
            snapshot.appendSections([sections.count])
            snapshot.appendItems(links.map { .link($0) }, toSection: sections.count)
        }
        dataSource?.apply(snapshot, animatingDifferences: false)
        if headed(0), let header = grid.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0)) as? FilesSectionHeader {
            configureHeader(header, section: 0)
        }
        grid.collectionViewLayout?.invalidateLayout()
        if let position {
            grid.layoutSubtreeIfNeeded()
            restoreOffset(position)
        }
        // The selected file stays selected through a redraw, where it is still listed (the keyboard's place, rule 4).
        if let selected, let path = dataSource?.indexPath(for: selected), grid.selectionIndexPaths != [path] {
            grid.selectionIndexPaths = [path]
        }
        let footer = FilesTabFooter(content: content, backward: model.backward, scanningOlder: model.scanningOlder)
        statusLabel.stringValue = footer.text
        let state = FilesTabState(content: content, footer: footer, loadingShown: loadingShown, hasLinks: !links.isEmpty)
        let unmatched = !words.isEmpty && shownEntries.isEmpty && links.isEmpty
        let visibleState: FilesTabState = unmatched && (state == .grid || state == .empty || state == .earlier) ? .noMatches : state
        canLoadOlder = footer.offersOlder
        olderButton.isHidden = !canLoadOlder || visibleState == .earlier
        showState(visibleState, content: content)
        view.needsLayout = true
        hover.recompute()
        // If the hovered item disappeared or moved to another column, don't offer
        // the incoming file's actions under a pointer that hasn't moved.
        if keep, let pointed, hover.current?.event != pointed {
            hover.pauseUntilPointerMoves()
        }
        if live, let viewer, viewer.isShown, content.displayed != nil {
            viewer.replaceItems(listed.compactMap(MediaViewerItem.init))
        }
    }

    /// Gives a configured item the bar's answer, the focus, and what its bar, its menu and its VoiceOver actions do.
    private func prepare(_ item: NSCollectionViewItem, for entry: MediaItem) {
        guard let item = item as? FilesThumbnailItem else {
            return
        }
        if let image = previews[entry.id]?.image {
            item.thumbnailArrived(image, for: entry.id)
        }
        item.focused = grid.focused
        item.listingParent = gridArea
        item.bar.onAction = { [weak self] action, anchor in self?.perform(action, on: entry, from: anchor) }
        item.bar.onFocusChange = { [weak self] in self?.focusMoved() }
        item.makeMenu = { [weak self] in self?.mediaMenu(for: entry) }
        item.menuActions = { [weak self] in self?.availableMenuActions(for: entry) ?? [] }
        item.originalChanged = { [weak self] in self?.showBars() }
        item.onMenuAction = { [weak self] action in self?.perform(action, on: entry) }
        item.selectionChanged = { [weak self, weak item] in
            guard let self, let item, item.showsBar, grid.focused, hover.current == nil else { return }
            showBar(for: item, target: item.isSelected ? .item(entry.id) : nil)
        }
        showBar(for: item, target: barTarget())
    }

    private func showBar(for item: FilesThumbnailItem, target: FilesHoverTarget?) {
        guard let entry = item.entry else { return }
        if item.showHover(target, actions: barActions(for: entry)) { lookChanges += 1 }
        if item.hovered { item.bar.applyOriginalAvailability(originalState(for: entry)) }
    }

    /// The bar's actions for `entry`: Save…, Forward… while a conversation qualifies, Show in Conversation, and ⋯.
    package func barActions(for entry: MediaItem) -> [FilesItemAction] {
        FilesItemAction.offered(canForward: actions.canForward())
    }

    /// The hover's answer under `point` (window coordinates): the item the grid lays out there, or the bar's action
    /// under it while that item's bar shows; none where something else lies over the grid and takes the click, or off
    /// any item.
    private func hoverTarget(at point: CGPoint) -> FilesHoverTarget? {
        guard case .view(let hit) = grid.windowHit(at: point), hit.isDescendant(of: scroll), !scroll.isHidden,
            let path = grid.indexPathForItem(at: grid.convert(point, from: nil)), let id = entry(at: path)?.id
        else {
            return nil
        }
        if let action = (grid.item(at: path) as? FilesThumbnailItem)?.barAction(at: point) {
            return .action(id, action)
        }
        return .item(id)
    }

    /// Shows the pointing hand while the hover is on an item, and the bars for the hover's new answer.
    private func showHover() {
        if hover.current == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.follow(.pointingHand)
        }
        showBars()
    }

    /// Where the one bar the grid shows goes (C51's rule: over the hovered or the keyboard-selected item): the item
    /// whose bar holds the keyboard focus, so a focused button never hides under it; else the hover's answer; else, while
    /// the grid holds the focus, its selected item, so the bar's actions are on the Tab key's way. The grid reports
    /// taking focus inside `becomeFirstResponder`, before the window points its `firstResponder` at the grid.
    private func barTarget() -> FilesHoverTarget? {
        let responder = FormKit.window(of: view)?.firstResponder as? NSView
        if let button = responder as? IconButton,
            let held = grid.visibleItems().compactMap({ $0 as? FilesThumbnailItem }).first(where: { button.isDescendant(of: $0.bar) })?.entry?.id
        {
            return hover.current?.event == held ? hover.current : .item(held)
        }
        if let current = hover.current {
            return current
        }
        guard responder === grid || grid.focused, let selected = grid.selectionIndexPaths.first.flatMap(entry(at:)) else {
            return nil
        }
        return .item(selected.id)
    }

    /// Shows the bar on the loaded item `barTarget()` names and on no other, the button the hover is on lit.
    private func showBars() {
        let target = barTarget()
        for case let item as FilesThumbnailItem in grid.visibleItems() { showBar(for: item, target: target) }
    }

    /// Follows active opens in the same account without creating a download demand.
    private func followOriginals() {
        guard let originals else { return }
        _ = withObservationTracking {
            (originals.pending, originals.gone)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.followOriginals()
                    self?.showBars()
                }
            }
        }
    }

    /// Whether this file is being downloaded or decrypted, or gone from the server, as used by each affordance on the
    /// Files tab.
    private func originalState(for entry: MediaItem) -> OriginalFileActionState {
        let openElsewhere: Bool
        switch GalleryMediaRequests.original(of: entry) {
        case .request(let request):
            if originals?.gone.contains(request.key) == true {
                return OriginalFileActionState(unavailableBecause: MediaStrings.openGone)
            }
            openElsewhere = originals?.pending.contains(request.key) == true
        case .noSource, .undecryptable:
            openElsewhere = false
        }
        let pending = openElsewhere || loaded(entry.id)?.preparingOriginal == true
        return OriginalFileActionState(pendingReason: pending ? MediaStrings.viewerAvailableAfterDownload : nil)
    }

    /// The keyboard focus moved onto or off the grid or a bar's button: the bars follow now, and again once the window
    /// has finished moving it (a view resigning the focus is told before its successor takes it).
    private func focusMoved() {
        showBars()
        tasks.onNextTurn { [weak self] in self?.showBars() }
    }

    /// The selection moved (a click, the arrow keys): the bar follows it while the grid holds the focus.
    package func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        showBars()
    }

    /// The selection was taken away.
    package func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        showBars()
    }

    /// Every entry of the tab as VoiceOver reaches it, in the shown order (DESIGN.md 3.13.8): the loaded item's view for
    /// an entry on screen, and for one the grid has not loaded (it lays out only what is near the visible rect) a
    /// stand-in that reads the same name, is pressed to scroll to the entry and open it, and offers its menu's actions,
    /// so a VoiceOver user can reach and name every file, not only the ones that fit.
    func itemElements() -> [Any] {
        let loaded = Dictionary(
            grid.visibleItems().compactMap { $0 as? FilesThumbnailItem }.compactMap { item in item.entry.map { ($0.id, item.view) } },
            uniquingKeysWith: { first, _ in first })
        let header = headed(0)
            ? grid.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 0)) as? FilesSectionHeader
            : nil
        let heading: [Any] = header?.elements ?? []
        let files = shownEntries.map { entry -> Any in
            if let view = loaded[entry.id] {
                return view
            }
            if let standIn = standIns[entry.id] {
                return standIn
            }
            let standIn = FilesItemElement(tab: self, entry: entry, parent: gridArea)
            standIns[entry.id] = standIn
            return standIn
        }
        let linkHeading = headed(sections.count)
            ? grid.supplementaryView(forElementKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: sections.count))
                as? FilesSectionHeader : nil
        let linkButtons: [Any] = linkHeading?.elements ?? []
        return heading + files + linkButtons + links.map { link in
            if let existing = linkStandIns[link] { return existing }
            let element = FilesLinkElement(link: link, tab: self)
            linkStandIns[link] = element
            return element
        }
    }

    /// Where the grid lays out the item of `entry`, in screen coordinates, whether or not it is on screen; zero when the
    /// entry is no longer shown.
    func screenFrame(of entry: MediaItem) -> NSRect {
        guard let path = path(of: entry.id), let window = FormKit.window(of: grid),
            let frame = grid.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame
        else {
            return .zero
        }
        return window.convertToScreen(grid.convert(frame, to: nil))
    }

    /// Scrolls the grid until the item of `entry` is on screen and selects it, as the arrow keys would; returns whether
    /// the entry is still shown.
    @discardableResult
    func reveal(_ entry: MediaItem) -> Bool {
        guard let path = path(of: entry.id) else {
            return false
        }
        grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        grid.selectionIndexPaths = [path]
        showBars()
        return true
    }

    /// The VoiceOver press of an entry the grid had not loaded: scrolls to it and opens it, as the loaded item's press does.
    func pressStandIn(of entry: MediaItem) {
        guard reveal(entry) else {
            return
        }
        open(entry)
    }

    /// The loaded item of `id`, if the grid has it.
    private func loaded(_ id: EventId) -> FilesThumbnailItem? {
        grid.visibleItems().compactMap { $0 as? FilesThumbnailItem }.first { $0.entry?.id == id }
    }

    /// The items whose bar is drawn, read from the views (tests).
    package var litItems: [EventId] {
        grid.visibleItems().compactMap { $0 as? FilesThumbnailItem }.filter { !$0.bar.isHidden }.compactMap { $0.entry?.id }
    }

    /// The actions the bar of `id` shows (tests).
    package func shownActions(on id: EventId) -> [FilesItemAction] {
        loaded(id)?.bar.actions ?? []
    }

    /// The frame of the item of `id`, in window coordinates (tests).
    package func windowFrame(of id: EventId) -> CGRect? {
        loaded(id).map { $0.view.convert($0.view.bounds, to: nil) }
    }

    /// The frame of the bar button of `action` on `id`, in window coordinates (tests).
    package func windowFrame(of action: FilesItemAction, on id: EventId) -> CGRect? {
        loaded(id)?.bar.button(for: action).map { $0.convert($0.bounds, to: nil) }
    }

    /// The bar button of `action` on `id` (tests press it).
    package func barButton(_ action: FilesItemAction, on id: EventId) -> NSButton? {
        loaded(id)?.bar.button(for: action)
    }

    /// Whether the loaded item of `id` draws a thumbnail it was given rather than its symbol or the document glyph (tests
    /// and renders); nil while the grid has not loaded it.
    package func drawsThumbnail(_ id: EventId) -> Bool? {
        loaded(id)?.drawsThumbnail
    }

    /// The thumbnail the item of `id` draws, if it is loaded and drew one: the media viewer's first picture (C71).
    package func thumbnail(of id: EventId) -> CGImage? {
        loaded(id)?.drawnThumbnail
    }

    /// The item view of `id` as VoiceOver and a secondary click reach it (tests read its actions and menu).
    package func itemView(of id: EventId) -> NSView? {
        loaded(id)?.view
    }

    /// The row fill drawn behind the document row of `id`, nil for none (tests read the layer).
    package func rowFill(of id: EventId) -> CGColor? {
        (loaded(id) as? FilesDocumentItem)?.fillColour
    }

    /// The edge drawn around the tile of `id` (tests read the layer).
    package func tileEdge(of id: EventId) -> (colour: CGColor?, width: CGFloat)? {
        guard let tile = loaded(id) as? FilesTileItem else {
            return nil
        }
        return (tile.edgeColour, tile.edgeWidth)
    }

    /// How many items changed their look (bar shown or hidden) over the tab's life: a move inside one item changes
    /// none, a move from one item to the next changes two (tests count the cost of a move with it).
    package private(set) var lookChanges = 0

    /// Draws the selected item's edge for the grid holding the focus or not, and moves the bar with the focus.
    private func showFocus(_ focused: Bool) {
        if focused { lastSelection = nil }
        for item in grid.visibleItems() {
            (item as? FilesThumbnailItem)?.focused = focused
        }
        focusMoved()
    }

    /// Does the bar's `action` on `entry`; ⋯ shows the item's menu under `anchor`.
    package func perform(_ action: FilesItemAction, on entry: MediaItem, from anchor: NSView) {
        switch action {
        case .save: perform(.save, on: entry)
        case .forward: perform(.forward, on: entry)
        case .showInConversation: perform(.showInConversation, on: entry)
        case .more: mediaMenu(for: entry).popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
        }
    }

    /// Does the menu's `action` on `entry`, as its item, its bar's button or its VoiceOver action asks.
    package func perform(_ action: FilesMenuAction, on entry: MediaItem) {
        guard !action.usesOriginal || originalState(for: entry).enabled else { return }
        switch action {
        case .openInQuickLook: open(entry)
        case .save: actions.save(entry)
        case .copyImage: actions.copyImage(entry)
        case .copyLink: actions.copyLink(entry)
        case .forward: actions.forward(entry)
        case .showInConversation: actions.show(entry)
        }
    }

    /// The menu's actions for `entry` now: Copy Image for an image alone, Forward… while a conversation qualifies.
    package func menuActions(for entry: MediaItem) -> [FilesMenuAction] {
        FilesMenuAction.offered(for: entry.kind, canForward: actions.canForward())
    }

    /// Actions VoiceOver can invoke directly for this file.
    func availableMenuActions(for entry: MediaItem) -> [FilesMenuAction] {
        let enabled = originalState(for: entry).enabled
        return menuActions(for: entry).filter { !$0.usesOriginal || enabled }
    }

    /// The menu of `entry`, which ⋯ and a secondary click open: Open in Quick Look, Save…, Copy Image for an image, Copy
    /// Link, Forward… while a conversation qualifies, the Share submenu (the system's sharing services over the original,
    /// which is fetched and decrypted only when a service asks for it) and Show in Conversation. Share is the menu's
    /// alone: a submenu is no VoiceOver action, and VoiceOver reaches it through the menu.
    package func mediaMenu(for entry: MediaItem) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let original = originalState(for: entry)
        for action in menuActions(for: entry) {
            if action == .showInConversation, let share = actions.shareItem(entry) {
                if !original.enabled { original.apply(to: share) }
                menu.addItem(share)
            }
            let item = NSMenuItem(title: action.name, action: #selector(mediaMenuChosen(_:)), keyEquivalent: "")
            if let command = SearchCallFileShortcuts.fileActions.first(where: { $0.1 == action })?.0 {
                ShortcutBindings.shared.showKey(for: command, in: item)
            }
            item.target = self
            item.representedObject = FilesMenuPick(entry: entry, action: action)
            if action.usesOriginal { original.apply(to: item) }
            menu.addItem(item)
        }
        return menu
    }

    /// Takes the menu's choice.
    @objc package func mediaMenuChosen(_ item: NSMenuItem) {
        guard let pick = item.representedObject as? FilesMenuPick else {
            return
        }
        perform(pick.action, on: pick.entry)
    }

    /// Shows `state` in place of the grid.
    private func showState(_ state: FilesTabState, content: GalleryContent) {
        let scanned = content.displayed?.scannedRows ?? 0
        if state == .earlier, earlierRows == scanned { return }
        earlierRows = state == .earlier ? scanned : nil
        let appearance = DesignAppearance(view.effectiveAppearance)
        let shown: NSView?
        switch state {
        case .grid:
            shown = nil
        case .waiting:
            shown = NSView()
        case .noMatches:
            let clear = StateAction(title: L10n.shortcutClearSearch()) { [weak self] in
                guard let self else { return }
                searchField.stringValue = ""
                searchChanged()
                FormKit.window(of: view)?.makeFirstResponder(searchField)
            }
            shown = TextStateView(title: L10n.searchNoResults(), body: L10n.designSearchNoResultsBody(), actions: [clear], appearance: appearance)
        case .earlier:
            let older = StateAction(title: L10n.filesTabSearchOlder()) { [weak self] in self?.loadOlder() }
            let progress = L10n.filesTabOlderMatchesBody(count: scanned.formatted())
            shown = TextStateView(title: L10n.filesTabNoRecentMatches(), body: progress, actions: [older], appearance: appearance)
        case .loading:
            shown = SkeletonPlaceholderView(shapes: skeletonShapes(), fade: .none, label: MediaStrings.loading, frame: gridArea.frame) { native in
                FabricColor.resolved(SkeletonSurface.card.role, in: DesignAppearance(native)).color
            }
        case .empty:
            let words = switch (segment, visualFilter) {
            case (.all, _): (MediaStrings.noFiles, MediaStrings.noFilesBody)
            case (.photosAndVideos, .videos): (MediaStrings.noVideos, MediaStrings.noVideosBody)
            case (.photosAndVideos, .photos): (MediaStrings.noPhotos, MediaStrings.onlyPhotosBody)
            case (.photosAndVideos, .all): (MediaStrings.noPhotosOrVideos, MediaStrings.noPhotosBody)
            case (.documents, _): (MediaStrings.noDocuments, MediaStrings.noDocumentsBody)
            case (.links, _): (L10n.filesNoLinks(), L10n.filesNoLinksBody())
            }
            shown = TextStateView(title: words.0, body: words.1, appearance: appearance, emptyTab: true)
        case .failed:
            let retry = StateAction(title: MediaStrings.tryAgain) { [weak self] in self?.model.refresh() }
            shown = TextStateView(title: MediaStrings.filesReadFailed, body: MediaStrings.filesReadFailedBody, actions: [retry], appearance: appearance)
        }
        // Hiding the focused grid otherwise transfers focus to global search and opens Recent Conversations.
        let window = FormKit.window(of: view)
        if shown != nil, let focused = window?.firstResponder as? NSView, focused.isDescendant(of: gridArea) {
            window?.makeFirstResponder(view)
        }
        scroll.isHidden = shown != nil
        (view as? FilesTabSurface)?.showState(shown)
        if shown == nil, window?.firstResponder === view {
            window?.makeFirstResponder(grid)
        }
        showsNothingYet =
            switch state {
            case .waiting: returning?.editing == nil
            case .grid, .loading, .empty, .earlier, .noMatches, .failed: false
            }
        mayShowSomething?()
    }

    /// The skeleton's shapes for the segment: two rows of tiles, or four document rows.
    private func skeletonShapes() -> [SkeletonPlaceholderShape] {
        switch segment {
        case .photosAndVideos, .all:
            return FileLoadingLayout.previews(width: view.bounds.width).map { SkeletonPlaceholderShape(frame: $0, radius: PersonPictureTokens.radius(side: $0.width)) }
        case .documents, .links:
            return FileLoadingLayout.documents(barHeight: FabricMetric.skeletonBarHeight).enumerated().map { index, frame in
                let radius = index.isMultiple(of: 3) ? PersonPictureTokens.radius(side: frame.width) : FabricMetric.skeletonBarRadius
                return SkeletonPlaceholderShape(frame: frame, radius: radius)
            }
        }
    }

    /// Shows skeletons once the loading wait passed without the first read ending (C38: nothing for 150 ms).
    private func scheduleLoadingState() {
        let clock = clock
        let deadline = clock.now().advanced(by: .seconds(MotionToken.loadingDelay.seconds))
        tasks.spawn { [weak self] in
            try? await clock.sleep(until: deadline)
            self?.loadingWaitPassed()
        }
    }

    /// Records the loading wait's end and redraws.
    private func loadingWaitPassed() {
        loadingShown = true
        redraw()
    }

    /// Shows the pressed pill's segment.
    @objc private func pillPressed(_ sender: FilterPill) {
        guard let index = pills.firstIndex(where: { $0 === sender }) else {
            return
        }
        choose(FilesTabSegment.allCases[index])
    }

    /// Narrows the shown files to the typed words.
    @objc private func searchChanged() {
        guard query != searchField.stringValue else { return }
        returning = nil
        lastSelection = nil
        query = searchField.stringValue
        redraw()
    }

    package func controlTextDidChange(_ notification: Notification) {
        searchChanged()
    }

    /// Enter the results without opening a document or a link. The next
    /// Return acts on the visibly selected item through the grid's own keys.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText(), selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.insertNewline(_:))
        else { return false }
        searchChanged()
        guard !scroll.isHidden, let window = FormKit.window(of: grid), grid.selectFirstResult() else { return true }
        return window.makeFirstResponder(grid)
    }

    /// Shows `segment` (tests, the pills and See all) and asks the model for its files.
    package func choose(_ segment: FilesTabSegment) {
        guard segment != self.segment else {
            return
        }
        returning = nil
        lastSelection = nil
        self.segment = segment
        for (pill, shown) in zip(pills, FilesTabSegment.allCases) {
            pill.isChosen = shown == segment
        }
        refreshFilterButton()
        applyFilter()
    }

    /// Shows `filter` in Photos & Videos (tests, the menu and its shortcuts), moving to Media, where the filter lives.
    package func choose(_ filter: FilesTabVisualFilter) {
        returning = nil
        visualFilter = filter
        guard segment == .photosAndVideos else {
            choose(FilesTabSegment.photosAndVideos)
            return
        }
        refreshFilterButton()
        applyFilter()
    }

    /// Which items the selected segment and filter can show.
    private var currentFilter: GalleryFilter {
        switch (segment, visualFilter) {
        case (.all, _): .all
        case (.documents, _): .documents
        case (.links, _): .links
        case (.photosAndVideos, .photos): .images
        case (.photosAndVideos, .videos): .videos
        case (.photosAndVideos, .all): .photosAndVideos
        }
    }

    /// Asks the model for the kinds of the segment and the filter.
    private func applyFilter() {
        sizeItems(width: scroll.frame.width)
        grid.collectionViewLayout?.invalidateLayout()
        if model.filter == currentFilter {
            redraw()
        } else {
            model.setFilter(currentFilter)
        }
    }

    /// Shows the filter select in Media alone, reading the shown filter.
    private func refreshFilterButton() {
        filterButton.isHidden = segment != .photosAndVideos
        filterButton.committedChoice = visualFilter.label
        filterButton.commandMenu = filterMenu
        filterButton.setAccessibilityValue(visualFilter.label)
        view.needsLayout = true
    }

    /// The select in Slack's sort place: 13 pt Bold words, Slack's caret and grey edge.
    private func makeFilterSelect() -> CommandSelectView {
        let edge = InsideEdgeLayer()
        let words = NSTextField(labelWithString: "")
        words.font = FabricFont.font(size: 13, weight: .bold, design: .standard)
        let select = CommandSelectView(
            choice: visualFilter.label, choices: filterMenu, label: MediaStrings.filter, title: words,
            glyph: IconOutline.caretDown.image(side: 16), edgeLayer: edge,
            placeEdge: { bounds, radius, colour in
                edge.place(in: bounds, radius: radius, width: SelectMetrics.outlineWidth, colour: colour.cgColor)
            },
            colours: { native, _ in
                let appearance = DesignAppearance(native)
                return SelectColours(
                    fill: FabricColor.resolved(.filterPillFill, in: appearance).color,
                    edge: FabricColor.resolved(.filesFieldEdge, in: appearance).color,
                    ink: FabricColor.resolved(.filterPillInk, in: appearance).color)
            })
        select.toolTip = MediaStrings.filter
        return select
    }

    /// The search field: Slack's 36 pt field with its magnifier and grey edge.
    private static func makeSearchField() -> MemberLookupField {
        let field = MemberLookupField(editorFont: FabricFont.font(size: 15, weight: .regular, design: .standard), palette: { native in
            let appearance = DesignAppearance(native)
            return MemberLookupField.Palette(
                ink: FabricColor.resolved(.bodyText, in: appearance).color, fill: FabricColor.resolved(.tabField, in: appearance).color,
                edge: FabricColor.resolved(.filesFieldEdge, in: appearance).color,
                placeholder: FabricColor.resolved(.filesFieldPlaceholder, in: appearance).color)
        }) { ink in
            BandSearchField.tinted(IconOutline.search.image(side: 20), ink)
        }
        field.placeholderString = MediaStrings.search
        field.setVoiceOverLabel(MediaStrings.searchLabel)
        field.sendsSearchStringImmediately = true
        field.identifier = NSUserInterfaceItemIdentifier("fabric.files.search")
        return field
    }

    /// Whether `entry` shows as a tile (a photo or a video) rather than a row.
    static func isVisual(_ entry: MediaItem) -> Bool {
        entry.kind == .image || entry.kind == .video
    }

    /// Match the visible name and sender together, so a name and part of a filename can narrow the same list.
    static func matching(_ entries: [MediaItem], query: String) -> [MediaItem] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else {
            return entries
        }
        return entries.filter { entry in
            let name = entry.shownName
            let sender = entry.header.senderLabel.userText.revealForDisplay()
            return words.allSatisfy { name.localizedStandardContains($0) || sender.localizedStandardContains($0) }
        }
    }

    private func configureHeader(_ header: FilesSectionHeader, section: Int) {
        let links = isLinkSection(section)
        header.title.stringValue = links ? L10n.filesLinksPill() : MediaStrings.mediaSection
        header.seeAll.isHidden = links || !morePhotos
        header.onSeeAll = { [weak self] in self?.choose(.photosAndVideos) }
    }

    private func entry(at path: IndexPath) -> MediaItem? {
        guard sections.indices.contains(path.section), sections[path.section].indices.contains(path.item) else {
            return nil
        }
        return sections[path.section][path.item]
    }

    /// Where the grid shows the entry of `id`.
    private func path(of id: EventId) -> IndexPath? {
        for (section, entries) in sections.enumerated() {
            if let item = entries.firstIndex(where: { $0.id == id }) {
                return IndexPath(item: item, section: section)
            }
        }
        return nil
    }

    /// The grid's place of the shown entry at `index` in `shownEntries`.
    private func path(atShown index: Int) -> IndexPath? {
        shownEntries.indices.contains(index) ? path(of: shownEntries[index].id) : nil
    }

    /// A tile for a photo or a video, a full-width row for any other file.
    package func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        let width = scroll.frame.width
        guard let entry = entry(at: indexPath), Self.isVisual(entry) else {
            return CGSize(width: max(width - 2 * Self.sideInset, 1), height: Self.rowHeight)
        }
        let geometry = FileGridGeometry(width: width)
        return CGSize(width: geometry.side, height: geometry.height)
    }

    /// The All view heads its photos and videos.
    package func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> NSSize {
        headed(section) ? CGSize(width: scroll.frame.width, height: FilesSectionHeader.height) : .zero
    }

    /// The All view leaves Slack's wider gap under its photos and videos; an empty section takes no room.
    package func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, insetForSectionAt section: Int) -> NSEdgeInsets {
        guard isLinkSection(section) || (sections.indices.contains(section) && !sections[section].isEmpty) else {
            return NSEdgeInsetsZero
        }
        let bottom = headed(section) ? Self.sectionGap : FileEntryMetrics.gap
        // Flow layout otherwise stretches the gaps between thumbnails to fill the row,
        // even when only two fit. Match the fixed pitch of the loading placeholders.
        if sections.indices.contains(section), let entry = sections[section].first, Self.isVisual(entry) {
            let geometry = FileGridGeometry(width: scroll.frame.width)
            return NSEdgeInsets(top: 0, left: Self.sideInset, bottom: bottom, right: geometry.trailingInset)
        }
        return NSEdgeInsets(top: 0, left: Self.sideInset, bottom: bottom, right: Self.sideInset)
    }

    /// Whether `section` is the All view's photos and videos, with something in it.
    private func headed(_ section: Int) -> Bool {
        segment == .all && (isLinkSection(section) || (section == 0 && sections.first?.isEmpty == false))
    }

    /// Links follow the file sections in All, and are the sole section in Links.
    private func isLinkSection(_ section: Int) -> Bool { section == sections.count && !links.isEmpty }

    /// The gap under the All view's photos and videos.
    private static let sectionGap: CGFloat = 16

    /// The filter button's menu: Photos, Videos, All, the shown one checked.
    package var filterMenu: NSMenu {
        let menu = NSMenu()
        for filter in FilesTabVisualFilter.allCases {
            let item = NSMenuItem(title: filter.label, action: #selector(filterChosen(_:)), keyEquivalent: "")
            if let command = SearchCallFileShortcuts.fileFilters.first(where: { $0.1 == filter })?.0 {
                ShortcutBindings.shared.showKey(for: command, in: item)
            }
            item.target = self
            item.representedObject = FilesTabVisualFilter.allCases.firstIndex(of: filter)
            item.state = filter == visualFilter ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Pops the filter menu under the button.
    @objc private func showFilterMenu() {
        filterButton.performClick(nil)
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

    /// Gives the tab's controls shortcuts while the tab is displayed.
    package func installShortcuts(in window: ShellWindow) {
        let shortcuts = window.shortcuts
        let inTab = { [weak self, weak window] in
            guard let self, let window else { return false }
            return FormKit.window(of: self.view) === window && !self.view.isHiddenOrHasHiddenAncestor && MediaViewer.showing(in: window) == nil
        }
        for (command, segment) in SearchCallFileShortcuts.fileSegments {
            shortcuts.register(command, isInScope: inTab, isEnabled: { [weak self] in self?.segment != segment },
                               perform: { [weak self] in self?.choose(segment) })
        }
        for (command, filter) in SearchCallFileShortcuts.fileFilters {
            shortcuts.register(command, isInScope: inTab, isEnabled: { [weak self] in self != nil },
                               perform: { [weak self] in self?.choose(filter) })
        }
        for (command, action) in SearchCallFileShortcuts.fileActions {
            shortcuts.register(command, isInScope: inTab, isEnabled: { [weak self] in
                guard let self, let entry = self.selectedEntry else { return false }
                return self.menuActions(for: entry).contains(action)
            }, perform: { [weak self] in
                guard let self, let entry = self.selectedEntry else { return }
                self.perform(action, on: entry)
            })
        }
        shortcuts.register(SearchCallFileShortcuts.fileMoreActions, isInScope: inTab,
                           isEnabled: { [weak self] in self?.selectedEntry != nil }, perform: { [weak self] in
            guard let self, let entry = selectedEntry else { return }
            perform(.more, on: entry, from: gridArea)
        })
        shortcuts.register(SearchCallFileShortcuts.shareFile, isInScope: inTab, isEnabled: { [weak self] in
            guard let self, let entry = selectedEntry else { return false }
            return actions.shareItem(entry)?.submenu != nil
        }, perform: { [weak self] in
            guard let self, let entry = selectedEntry, let menu = actions.shareItem(entry)?.submenu else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: gridArea.bounds.maxY), in: gridArea)
        })
        shortcuts.register(SearchCallFileShortcuts.openFile, isInScope: inTab, isEnabled: { [weak self] in self?.selectedEntry != nil },
                           perform: { [weak self] in self?.openSelection() })
        shortcuts.register(SearchCallFileShortcuts.loadOlderFiles, isInScope: inTab, isEnabled: { [weak self] in self?.canLoadOlder == true },
                           perform: { [weak self] in self?.loadOlder() })
        shortcuts.register(SearchCallFileShortcuts.fileFilterMenu, isInScope: inTab, isEnabled: { [weak self] in self?.filterButton.isHidden == false },
                           perform: { [weak self] in self?.showFilterMenu() })
        shortcuts.register(SearchCallFileShortcuts.retryFiles, isInScope: inTab, isEnabled: { [weak self] in
            if case .failed? = self?.model.content { return true }
            return false
        }, perform: { [weak self] in self?.model.refresh() })
    }

    /// The selected item whose context menu would be offered now.
    fileprivate var selectedEntry: MediaItem? {
        grid.selectionIndexPaths.first.flatMap(entry(at:))
    }

    /// Opens the selected item.
    private func openSelection() {
        if let path = grid.selectionIndexPaths.first, case .link(let link)? = dataSource?.itemIdentifier(for: path) {
            actions.openURL(link.url)
            return
        }
        guard let selected = selectedEntry, let index = shownEntries.firstIndex(where: { $0.id == selected.id }) else {
            return
        }
        actions.open(shownEntries, index)
    }

    /// Activates a still-listed link from its VoiceOver element.
    fileprivate func openListedLink(_ link: GalleryLink) -> Bool {
        guard links.contains(link) else { return false }
        actions.openURL(link.url)
        return true
    }

    /// Where the grid lays out the link.
    fileprivate func screenFrame(of link: GalleryLink) -> NSRect {
        guard let path = dataSource?.indexPath(for: .link(link)), let window = FormKit.window(of: grid),
              let frame = grid.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame else { return .zero }
        return window.convertToScreen(grid.convert(frame, to: nil))
    }

    private func open(_ entry: MediaItem) {
        guard reveal(entry) else { return }
        // All shows one strip of photos. Paging continues through the other
        // matches in the same order as See all, without changing the filter.
        let candidates = segment == .all && Self.isVisual(entry) ? matchingEntries(model.content.entries) : shownEntries
        guard let index = candidates.firstIndex(where: { $0.id == entry.id }) else { return }
        actions.open(candidates, index)
    }

    package func followViewer(_ viewer: MediaViewer?) {
        if viewer == nil, let current = self.viewer?.sequence.current { reveal(current.media) }
        self.viewer = viewer
    }

    /// Every listed item may be dragged out.
    package func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.allSatisfy { entry(at: $0) != nil }
    }

    /// What a drag of the item at `indexPath` carries: a promise of its original, which fetches and decrypts nothing
    /// until a drop asks for the file (DESIGN.md 3.26.3).
    package func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard let entry = entry(at: indexPath) else {
            return nil
        }
        return FilesFilePromise(entry: entry, write: actions.writeFile)
    }

    /// The promise a drag of the item at `index` carries, as the grid asks for it when a drag starts (tests play the
    /// drop's side of it, with no drag session).
    package func dragPromise(at index: Int) -> FilesFilePromise? {
        path(atShown: index).flatMap { collectionView(grid, pasteboardWriterForItemAt: $0) } as? FilesFilePromise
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
        open(shownEntries[index])
    }
}

/// Keeps file event IDs and shared-link IDs distinct in the collection view.
nonisolated fileprivate enum FilesTabRowID: Hashable, Sendable {
    case file(EventId)
    case link(GalleryLink)
}

/// A clickable URL listed in Files & links.
private final class FilesLinkItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilesLinkItem")
    private let button = NSButton(title: "", target: nil, action: nil)
    private var open: (() -> Void)?

    override func loadView() {
        view = NSView()
        button.target = self
        button.action = #selector(pressed)
        button.isBordered = false
        button.alignment = .left
        button.lineBreakMode = .byTruncatingMiddle
        button.font = FabricFont.font(.listRow)
        button.contentTintColor = FabricColor.color(.link)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            button.topAnchor.constraint(equalTo: view.topAnchor),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func show(_ link: GalleryLink, open: @escaping () -> Void) {
        _ = view
        button.title = link.url.rawValue
        button.toolTip = link.url.rawValue
        self.open = open
    }

    @objc private func pressed() { open?() }
}

/// A URL as VoiceOver reads it even if the collection view has not loaded its item.
private nonisolated final class FilesLinkElement: NSAccessibilityElement {
    private let link: GalleryLink
    private weak var tab: FilesTabViewController?

    @MainActor
    init(link: GalleryLink, tab: FilesTabViewController) {
        self.link = link
        self.tab = tab
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(link.url.rawValue)
        setAccessibilityParent(tab.gridArea)
    }

    override func accessibilityFrame() -> NSRect {
        let tab = tab
        let link = link
        return MainActor.assumeIsolated { tab?.screenFrame(of: link) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
        let tab = tab
        let link = link
        return MainActor.assumeIsolated { tab?.openListedLink(link) ?? false }
    }
}

/// What the Files tab's items ask of the window.
package struct FilesTabActions {
    /// Opens the displayed web destination through the window.
    package var openURL: (LinkURL) -> Void
    /// Quick Look over the items from the one at an index.
    package var open: ([MediaItem], Int) -> Void
    /// The Share submenu over the original (DESIGN.md 3.26.3), whose file is fetched and decrypted only when a service
    /// asks for it; nil where the window cannot share it.
    package var shareItem: (MediaItem) -> NSMenuItem?
    /// Save… the original.
    package var save: (MediaItem) -> Void
    /// Forward… the message.
    package var forward: (MediaItem) -> Void
    /// Show the message in the conversation.
    package var show: (MediaItem) -> Void
    /// Copy the picture to the pasteboard.
    package var copyImage: (MediaItem) -> Void
    /// Copy the message's permalink to the pasteboard.
    package var copyLink: (MediaItem) -> Void
    /// Whether any conversation qualifies for Forward… now.
    package var canForward: () -> Bool
    /// Writes the original at a place a drop named (dragging out, DESIGN.md 3.26.3), decrypted for an encrypted room
    /// with no decrypted copy left behind; called only when the drop asks for the file.
    package var writeFile: FileWriter

    /// Actions from their parts.
    package init(
        open: @escaping ([MediaItem], Int) -> Void, shareItem: @escaping (MediaItem) -> NSMenuItem?, save: @escaping (MediaItem) -> Void,
        forward: @escaping (MediaItem) -> Void,
        show: @escaping (MediaItem) -> Void, copyImage: @escaping (MediaItem) -> Void, copyLink: @escaping (MediaItem) -> Void,
        canForward: @escaping () -> Bool, writeFile: @escaping FileWriter, openURL: @escaping (LinkURL) -> Void = { _ in }
    ) {
        self.open = open
        self.shareItem = shareItem
        self.save = save
        self.forward = forward
        self.show = show
        self.copyImage = copyImage
        self.copyLink = copyLink
        self.canForward = canForward
        self.writeFile = writeFile
        self.openURL = openURL
    }
}

/// A menu item's entry and action.
final class FilesMenuPick: NSObject {
    let entry: MediaItem
    let action: FilesMenuAction

    init(entry: MediaItem, action: FilesMenuAction) {
        self.entry = entry
        self.action = action
    }
}

/// The Files tab's segments, in their pills' order.
nonisolated package enum FilesTabSegment: Sendable, CaseIterable, Hashable {
    /// Every file: a row of photos and videos, then the other files.
    case all
    /// Documents and audio in rows.
    case documents
    /// Photos and videos in a grid.
    case photosAndVideos
    /// Web links shared in the conversation.
    case links

    /// The pill's label.
    @MainActor var label: String {
        switch self {
        case .all: MediaStrings.allPill
        case .documents: MediaStrings.filesPill
        case .photosAndVideos: MediaStrings.mediaPill
        case .links: L10n.filesLinksPill()
        }
    }
}

/// The filter of Photos & Videos, in its menu's order.
nonisolated package enum FilesTabVisualFilter: Sendable, CaseIterable, Hashable {
    /// Photos only.
    case photos
    /// Videos only.
    case videos
    /// Both.
    case all

    /// The menu item's title.
    @MainActor var label: String {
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
    init(content: GalleryContent, backward: PaginationActivity, scanningOlder: Bool = false) {
        if scanningOlder {
            (text, offersOlder, moreMayCome) = (MediaStrings.loadingHistory, false, true)
            return
        }
        switch content {
        case .loading, .failed:
            (text, offersOlder, moreMayCome) = ("", false, true)
        case .loaded(let output), .failedKeeping(let output, _):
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
    case grid
    /// Nothing yet: the first read has not ended and the loading wait has not passed.
    case waiting
    /// Skeletons.
    case loading
    /// The segment's empty state.
    case empty
    /// None of the messages searched so far matched. Older history is available on demand.
    case earlier
    /// A nonempty search filtered out all visible entries.
    case noMatches
    /// The first read failed.
    case failed

    /// The state of `content` with `footer`; `loadingShown` once the loading wait has passed.
    init(content: GalleryContent, footer: FilesTabFooter, loadingShown: Bool, hasLinks: Bool = false) {
        switch content {
        case .loading: self = loadingShown ? .loading : .waiting
        case .failed: self = .failed
        case .loaded(let output), .failedKeeping(let output, _):
            if !content.entries.isEmpty || hasLinks { self = .grid }
            else if footer.moreMayCome { self = .loading }
            else if footer.offersOlder, case .stored = output.older { self = .earlier }
            else { self = .empty }
        }
    }
}

/// An entry of the Files tab the grid has not loaded, as VoiceOver reaches it (`FilesTabViewController.itemElements()`):
/// a button named as the entry's item reads it, placed where the grid lays the item out, pressed to scroll to the entry
/// and open it, with the item's menu actions. `NSAccessibilityElement` is not main-actor isolated, so neither is this
/// subclass; assistive applications call it on the main thread, where it reaches the tab.
nonisolated final class FilesItemElement: NSAccessibilityElement {
    private weak var tab: FilesTabViewController?
    let entry: MediaItem

    /// The stand-in of `entry` in `tab`, a child of `parent`, the grid's area.
    @MainActor
    init(tab: FilesTabViewController, entry: MediaItem, parent: NSView) {
        self.tab = tab
        self.entry = entry
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(entry.spokenDescription)
        setAccessibilityParent(parent)
    }

    override func isAccessibilitySelected() -> Bool {
        let tab = tab
        let event = entry.id
        return MainActor.assumeIsolated { tab?.selectedEntry?.id == event }
    }

    /// Where the grid lays the entry out now, on the screen.
    override func accessibilityFrame() -> NSRect {
        let tab = tab
        let entry = entry
        return MainActor.assumeIsolated { tab?.screenFrame(of: entry) ?? .zero }
    }

    /// Enabled: an element of the app's own answers false by default, which VoiceOver reads as "dimmed".
    override func isAccessibilityEnabled() -> Bool {
        true
    }

    /// Scrolls to the entry and opens it, after the assistive application's call has been answered.
    override func accessibilityPerformPress() -> Bool {
        let tab = tab
        let entry = entry
        MainActor.assumeIsolated {
            TimelineMessageElement.afterAnswering { tab?.pressStandIn(of: entry) }
        }
        return tab != nil
    }

    /// The entry's menu actions, as the loaded item offers them, each run after the assistive application's call has
    /// been answered.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let tab = tab
        let entry = entry
        let offered: [(action: FilesMenuAction, name: String)] = MainActor.assumeIsolated {
            tab.map { tab in tab.availableMenuActions(for: entry).map { ($0, $0.name) } } ?? []
        }
        return offered.map { offer in
            NSAccessibilityCustomAction(name: offer.name) { [weak self] in
                self?.perform(offer.action)
                return true
            }
        }
    }

    /// Does the menu's `action` on the entry, on the main actor's next turn.
    private func perform(_ action: FilesMenuAction) {
        let tab = tab
        let entry = entry
        MainActor.assumeIsolated {
            TimelineMessageElement.afterAnswering { tab?.perform(action, on: entry) }
        }
    }
}
