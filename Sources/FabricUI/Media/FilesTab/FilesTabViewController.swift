package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricMedia
package import FabricPresentation
package import FabricRuntime

/// The conversation header's Files tab (DESIGN.md 3.13.8, 3.26.4): the conversation's gallery inside the card, in place
/// of the message list. A 44 pt top row holds the "Photos & Videos | Documents" switch, for Photos & Videos the filter
/// button (Photos, Videos, All) and the count; under it a grid of square tiles (Photos & Videos) or 56 pt rows
/// (Documents), newest first, and a footer that says when older messages are being looked through and offers Load
/// More where the search stopped.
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
/// let tab = FilesTabViewController(model: GalleryModel(context: context, room: room, filter: .photosAndVideos),
///     files: repository, limit: limit, formatter: formatter, clock: clock, actions: actions)
/// pane.showTabContent(tab)
/// ```
package final class FilesTabViewController: NSViewController, NSCollectionViewDelegate, TabContentWait {
    /// What the tab shows.
    package let model: GalleryModel
    /// Thumbnails.
    private let files: any MediaFiles
    /// Originals in progress elsewhere in this account.
    private let originals: OriginalMediaActivity?
    /// The automatic download limit of a tile's picture.
    private let limit: AutomaticDownloadLimit
    /// Days for the document rows.
    private let formatter: TimeFormatter
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any InstantClock
    /// What the items' actions do in the window.
    private let actions: FilesTabActions
    /// The grid's hover: the one item, or the one action of its bar, under the pointer.
    package let hover: HoverTracker<FilesHoverTarget>
    /// The pointing hand while the hover is on an item.
    package let pointerCursor = PointerCursor()
    /// Follows the clip view's scrolling, to decide the hover again under a resting pointer.
    private var scrolling: NotificationObservation?
    /// The tasks the tab owns (the loading wait).
    private let tasks = ModelTasks()
    /// The shown segment.
    package private(set) var segment = FilesTabSegment.photosAndVideos
    /// How far the tab is in choosing its first segment before the person picks one (C-404).
    private var opening = FilesTabOpening.photosAndVideos
    /// The filter of Photos & Videos.
    package private(set) var visualFilter = FilesTabVisualFilter.all
    /// The switch.
    package let segments = FilesSegmentedControl()
    /// The filter button of Photos & Videos.
    package let filterButton = KeyStopButton()
    /// The count.
    package let countLabel = FilesTabControls.label()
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
    /// The state shown in place of the grid (loading, empty, failed), if any.
    package private(set) var stateView: NSView?
    /// Whether the loading wait has passed while the first read has not ended.
    private var loadingShown = false
    /// Whether the tab shows nothing yet: no read ended and the loading wait has not passed (`TabContentWait`).
    package private(set) var showsNothingYet = true
    /// Called each time the tab may have stopped showing nothing (`TabContentWait`).
    package var mayShowSomething: (() -> Void)?
    /// The cells' data.
    private var dataSource: NSCollectionViewDiffableDataSource<Int, EventId>?
    /// The entries by event.
    private var entries: [EventId: GalleryEntry] = [:]
    /// The entries in their shown order.
    package private(set) var shownEntries: [GalleryEntry] = []
    /// The stand-ins VoiceOver reaches for the entries the grid has not loaded, by event (`FilesItemElement`).
    private var standIns: [EventId: FilesItemElement] = [:]

    /// The last visual layout before a resize.
    private var lastGrid: FileGridGeometry?
    /// The side insets.
    static let sideInset = FileEntryMetrics.tabInset
    /// A document row's height.
    static let rowHeight = FileEntryMetrics.documentHeight

    /// A tab over `model`; `files` serves thumbnails (an original only up to `limit`), `formatter` writes the rows'
    /// days, `clock` times the loading wait and the hover's trace, and `actions` does what the items ask in the window.
    package init(
        model: GalleryModel, files: any MediaFiles, limit: AutomaticDownloadLimit = AutomaticDownloadLimit(), formatter: TimeFormatter,
        clock: any InstantClock, actions: FilesTabActions, originals: OriginalMediaActivity? = nil
    ) {
        self.model = model
        self.files = files
        self.limit = limit
        self.formatter = formatter
        self.clock = clock
        self.actions = actions
        self.originals = originals
        hover = HoverTracker(container: .filesGrid, clock: clock)
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Builds the top row, the grid and the footer.
    override package func loadView() {
        let root = FilesTabSurface(segments: segments, filter: filterButton, count: countLabel, body: gridArea,
                                   status: statusLabel, action: olderButton) { appearance in
            FabricColor.resolved(.tabField, in: DesignAppearance(appearance)).color
        }
        root.contentResized = { [weak self] width in self?.sizeItems(width: width) }
        segments.keyboardNavigation = { [weak segments] in segments.map(ShellWindow.keyboardNavigation(for:)) ?? false }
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
        countLabel.font = FabricFont.font(size: FileEntryMetrics.tabMetaType, weight: .regular, design: .standard)
        countLabel.textColor = FabricColor.color(.metaText)
        countLabel.alignment = .right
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
        // Files are dragged out to other apps as copies (DESIGN.md 3.26.3); nothing is dropped inside the grid.
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask([], forLocal: true)
        grid.focusActions = { [weak self] in
            guard let self, let path = grid.selectionIndexPaths.first,
                  let item = grid.item(at: path) as? FilesThumbnailItem,
                  let button = item.bar.buttons.first(where: { $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor }),
                  let window = FormKit.window(of: grid) else { return false }
            return window.makeFirstResponder(button)
        }
        grid.onOpenSelection = { [weak self] in self?.openSelection() }
        grid.onFocus = { [weak self] focused in self?.showFocus(focused) }
        gridArea.itemElements = { [weak self] in self?.itemElements() ?? [] }
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.elementKind = { $0 == nil ? .none : .fileItem }
        hover.changed = { [weak self] _, _ in self?.showHover() }
        // The area is the group VoiceOver reads; the scroll view and the collection view would only hand an outside client
        // AppKit's own section of the loaded items, so they stand aside and their items read as the area's.
        scroll.setAccessibilityElement(false)
        grid.setAccessibilityElement(false)
        dataSource = NSCollectionViewDiffableDataSource(collectionView: grid) { [weak self] collection, indexPath, id in
            self?.item(in: collection, at: indexPath, for: id) ?? NSCollectionViewItem()
        }
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            guard let self else { return }
            hover.recompute(.scroll)
        }
        scroll.frame = gridArea.bounds
        scroll.autoresizingMask = [.width, .height]
        gridArea.addSubview(scroll)
        hover.install(on: scroll)
        view = root
        followOriginals()
        model.onUpdate = { [weak self] in self?.redraw() }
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
        let visual = segment == .photosAndVideos ? FileGridGeometry(width: width) : nil
        lastGrid = visual
        let size = visual.map { CGSize(width: $0.side, height: $0.side) }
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
        switch segment {
        case .photosAndVideos:
            let item = collection.makeItem(withIdentifier: FilesTileItem.identifier, for: indexPath)
            (item as? FilesTileItem)?.configure(entry, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            prepare(item, for: entry)
            return item
        case .documents:
            let item = collection.makeItem(withIdentifier: FilesDocumentItem.identifier, for: indexPath)
            let day = TimeFormatter.date(of: entry.timestamp).formatted(
                Date.FormatStyle(locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone).month(.abbreviated).day())
            (item as? FilesDocumentItem)?.configure(entry, day: day, files: files, limit: limit.bytes) { [weak self] in self?.open(entry) }
            prepare(item, for: entry)
            return item
        }
    }

    /// Draws the model's content: the items, the count, the footer and the state.
    private func redraw() {
        let content = model.content
        let selected = grid.selectionIndexPaths.first.map(\.item).flatMap { shownEntries.indices.contains($0) ? shownEntries[$0].id : nil }
        shownEntries = content.entries
        entries = Dictionary(content.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        standIns = standIns.filter { id, element in entries[id] == element.entry }
        var snapshot = NSDiffableDataSourceSnapshot<Int, EventId>()
        snapshot.appendSections([0])
        snapshot.appendItems(content.entries.map(\.id))
        dataSource?.apply(snapshot, animatingDifferences: false)
        // The selected file stays selected through a redraw, where it is still listed (the keyboard's place, rule 4).
        if let selected, let index = content.entries.firstIndex(where: { $0.id == selected }) {
            let path = IndexPath(item: index, section: 0)
            if grid.selectionIndexPaths != [path] {
                grid.selectionIndexPaths = [path]
            }
        }
        countLabel.stringValue = count(content)
        let footer = FilesTabFooter(content: content, backward: model.backward)
        if openingMoved(after: FilesTabState(content: content, footer: footer, loadingShown: loadingShown)) {
            return
        }
        statusLabel.stringValue = footer.text
        olderButton.isHidden = !footer.offersOlder
        showState(FilesTabState(content: content, footer: footer, loadingShown: loadingShown))
        view.needsLayout = true
        hover.recompute(.layout)
    }

    /// Gives a configured item the bar's answer, the focus, and what its bar, its menu and its VoiceOver actions do.
    private func prepare(_ item: NSCollectionViewItem, for entry: GalleryEntry) {
        guard let item = item as? FilesThumbnailItem else {
            return
        }
        item.focused = grid.focused
        item.listingParent = gridArea
        item.bar.onAction = { [weak self] action, anchor in self?.perform(action, on: entry, from: anchor) }
        item.bar.onFocusChange = { [weak self] in self?.focusMoved() }
        item.makeMenu = { [weak self] in self?.mediaMenu(for: entry) }
        item.menuActions = { [weak self] in self?.availableMenuActions(for: entry) ?? [] }
        item.originalChanged = { [weak self] in self?.showBars() }
        item.onMenuAction = { [weak self] action in self?.perform(action, on: entry) }
        item.showHover(barTarget(), actions: barActions(for: entry))
        if item.hovered {
            item.bar.applyOriginalAvailability(originalState(for: entry))
        }
    }

    /// The bar's actions for `entry`: Save…, Forward… while a conversation qualifies, Show in Conversation, and ⋯.
    package func barActions(for entry: GalleryEntry) -> [FilesItemAction] {
        FilesItemAction.offered(canForward: actions.canForward())
    }

    /// The hover's answer under `point` (window coordinates): the item the grid lays out there, or the bar's action
    /// under it while that item's bar shows; none where something else lies over the grid and takes the click, or off
    /// any item.
    private func hoverTarget(at point: CGPoint) -> FilesHoverTarget? {
        guard case .view(let hit) = grid.windowHit(at: point), hit.isDescendant(of: scroll), !scroll.isHidden,
            let path = grid.indexPathForItem(at: grid.convert(point, from: nil)), shownEntries.indices.contains(path.item)
        else {
            return nil
        }
        let id = shownEntries[path.item].id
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
        guard responder === grid || grid.focused,
            let index = grid.selectionIndexPaths.first?.item, shownEntries.indices.contains(index)
        else {
            return nil
        }
        return .item(shownEntries[index].id)
    }

    /// Shows the bar on the loaded item `barTarget()` names and on no other, the button the hover is on lit.
    private func showBars() {
        let target = barTarget()
        for item in grid.visibleItems() {
            guard let item = item as? FilesThumbnailItem, let entry = item.entry else {
                continue
            }
            if item.showHover(target, actions: barActions(for: entry)) {
                lookChanges += 1
            }
            if item.hovered {
                item.bar.applyOriginalAvailability(originalState(for: entry))
            }
        }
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
    private func originalState(for entry: GalleryEntry) -> OriginalFileActionState {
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
        return shownEntries.map { entry -> Any in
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
    }

    /// Where the grid lays out the item of `entry`, in screen coordinates, whether or not it is on screen; zero when the
    /// entry is no longer shown.
    func screenFrame(of entry: GalleryEntry) -> NSRect {
        guard let index = shownEntries.firstIndex(where: { $0.id == entry.id }), let window = FormKit.window(of: grid),
            let frame = grid.collectionViewLayout?.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
        else {
            return .zero
        }
        return window.convertToScreen(grid.convert(frame, to: nil))
    }

    /// Scrolls the grid until the item of `entry` is on screen and selects it, as the arrow keys would; returns whether
    /// the entry is still shown.
    @discardableResult
    func reveal(_ entry: GalleryEntry) -> Bool {
        guard let index = shownEntries.firstIndex(where: { $0.id == entry.id }) else {
            return false
        }
        let path = IndexPath(item: index, section: 0)
        grid.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        grid.selectionIndexPaths = [path]
        showBars()
        return true
    }

    /// The VoiceOver press of an entry the grid had not loaded: scrolls to it and opens it, as the loaded item's press does.
    func pressStandIn(of entry: GalleryEntry) {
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

    /// The action whose plate is drawn in the bar of `id` (tests).
    package func litAction(on id: EventId) -> FilesItemAction? {
        loaded(id).flatMap { item in item.bar.buttons.first { $0.isHovered }.flatMap { item.bar.action(of: $0) } }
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
        for item in grid.visibleItems() {
            (item as? FilesThumbnailItem)?.focused = focused
        }
        focusMoved()
    }

    /// Does the bar's `action` on `entry`; ⋯ shows the item's menu under `anchor`.
    package func perform(_ action: FilesItemAction, on entry: GalleryEntry, from anchor: NSView) {
        switch action {
        case .save: perform(.save, on: entry)
        case .forward: perform(.forward, on: entry)
        case .showInConversation: perform(.showInConversation, on: entry)
        case .more: mediaMenu(for: entry).popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
        }
    }

    /// Does the menu's `action` on `entry`, as its item, its bar's button or its VoiceOver action asks.
    package func perform(_ action: FilesMenuAction, on entry: GalleryEntry) {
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
    package func menuActions(for entry: GalleryEntry) -> [FilesMenuAction] {
        FilesMenuAction.offered(for: entry.kind, canForward: actions.canForward())
    }

    /// Actions VoiceOver can invoke directly for this file.
    func availableMenuActions(for entry: GalleryEntry) -> [FilesMenuAction] {
        let enabled = originalState(for: entry).enabled
        return menuActions(for: entry).filter { !$0.usesOriginal || enabled }
    }

    /// The menu of `entry`, which ⋯ and a secondary click open: Open in Quick Look, Save…, Copy Image for an image, Copy
    /// Link, Forward… while a conversation qualifies, the Share submenu (the system's sharing services over the original,
    /// which is fetched and decrypted only when a service asks for it) and Show in Conversation. Share is the menu's
    /// alone: a submenu is no VoiceOver action, and VoiceOver reaches it through the menu.
    package func mediaMenu(for entry: GalleryEntry) -> NSMenu {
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
            shown = SkeletonPlaceholderView(shapes: skeletonShapes(), fade: .none, label: MediaStrings.loading, frame: gridArea.frame) { native in
                FabricColor.resolved(SkeletonSurface.card.role, in: DesignAppearance(native)).color
            }
        case .empty:
            let empty =
                switch (segment, visualFilter) {
                case (.photosAndVideos, .videos):
                    TextStateView(title: MediaStrings.noVideos, body: MediaStrings.noVideosBody, appearance: appearance)
                case (.photosAndVideos, .photos):
                    TextStateView(title: MediaStrings.noPhotos, body: MediaStrings.onlyPhotosBody, appearance: appearance)
                case (.photosAndVideos, .all):
                    TextStateView(title: MediaStrings.noPhotosOrVideos, body: MediaStrings.noPhotosBody, appearance: appearance)
                case (.documents, _): TextStateView(title: MediaStrings.noDocuments, body: MediaStrings.noDocumentsBody, appearance: appearance)
                }
            // As high on the tab as Pins' empty words, measured over the whole tab (the owner saw them at two heights).
            empty.placement = .highOnTheField
            shown = empty
        case .failed:
            let retry = StateAction(title: MediaStrings.tryAgain) { [weak self] in self?.model.refresh() }
            shown = TextStateView(title: MediaStrings.filesReadFailed, body: MediaStrings.filesReadFailedBody, actions: [retry], appearance: appearance)
        }
        scroll.isHidden = shown != nil
        gridArea.isHidden = shown != nil
        let coversTheTab = if case .empty = state { true } else { false }
        if let shown {
            // Under the segments and the filter, which stay where they are and take their clicks over an empty tab.
            view.addSubview(shown, positioned: coversTheTab ? .below : .above, relativeTo: nil)
            stateView = shown
        }
        (view as? FilesTabSurface)?.stateCoversTheTab = coversTheTab
        (view as? FilesTabSurface)?.stateView = shown
        showsNothingYet =
            switch state {
            case .waiting: true
            case .grid, .loading, .empty, .failed: false
            }
        mayShowSomething?()
    }

    /// The skeleton's shapes for the segment: two rows of tiles, or four document rows.
    private func skeletonShapes() -> [SkeletonPlaceholderShape] {
        switch segment {
        case .photosAndVideos:
            return FileLoadingLayout.previews(width: view.bounds.width).map { SkeletonPlaceholderShape(frame: $0, radius: FabricMetric.avatarRadius(side: $0.width)) }
        case .documents:
            return FileLoadingLayout.documents(barHeight: MetricToken.skeleton.numbers[0]).enumerated().map { index, frame in
                let radius = index.isMultiple(of: 3) ? FabricMetric.avatarRadius(side: frame.width) : FabricMetric[.skeletonBarRadius]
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

    /// Switches between Photos & Videos and Documents.
    @objc private func segmentChanged() {
        let all = FilesTabSegment.allCases
        guard all.indices.contains(segments.selectedSegment) else {
            return
        }
        choose(all[segments.selectedSegment])
    }

    /// Shows `segment` (tests and the switch); the person's choice ends the tab's own first choice.
    package func choose(_ segment: FilesTabSegment) {
        opening = .settled
        show(segment)
    }

    /// Shows `segment` in the switch and asks the model for its files.
    private func show(_ segment: FilesTabSegment) {
        guard segment != self.segment else {
            return
        }
        self.segment = segment
        segments.selectedSegment = FilesTabSegment.allCases.firstIndex(of: segment) ?? 0
        refreshFilterButton()
        applyFilter()
    }

    /// Until the person picks, an empty Photos & Videos looks at Documents once and opens it when it holds files, so
    /// the tab never first answers that the room has nothing (C-404). The look is not drawn: the empty Photos & Videos
    /// state shows only after Documents also turned out empty. True when this redraw is part of that look.
    private func openingMoved(after state: FilesTabState) -> Bool {
        switch (opening, state) {
        case (.photosAndVideos, .empty) where visualFilter == .all:
            opening = .lookingAtDocuments(after: model.answers)
            show(.documents)
            return true
        case (.lookingAtDocuments(let asked), _) where model.answers == asked:
            return true
        case (.lookingAtDocuments, .empty), (.lookingAtDocuments, .failed):
            opening = .settled
            show(.photosAndVideos)
            return true
        case (.lookingAtDocuments, .waiting), (.lookingAtDocuments, .loading):
            return true
        case (.photosAndVideos, .grid), (.photosAndVideos, .failed), (.photosAndVideos, .empty), (.lookingAtDocuments, .grid):
            opening = .settled
            return false
        case (.photosAndVideos, .waiting), (.photosAndVideos, .loading), (.settled, _):
            return false
        }
    }

    /// Shows `filter` in Photos & Videos (tests and the menu).
    package func choose(_ filter: FilesTabVisualFilter) {
        opening = .settled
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
        filterMenu.popUp(positioning: nil, at: CGPoint(x: 0, y: filterButton.bounds.maxY + FileEntryMetrics.filterMenuGap), in: filterButton)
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
            shortcuts.register(command, isInScope: inTab, isEnabled: { [weak self] in self?.segment == .photosAndVideos },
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
        shortcuts.register(SearchCallFileShortcuts.loadOlderFiles, isInScope: inTab, isEnabled: { [weak self] in self?.olderButton.isHidden == false },
                           perform: { [weak self] in self?.loadOlder() })
        shortcuts.register(SearchCallFileShortcuts.fileFilterMenu, isInScope: inTab, isEnabled: { [weak self] in self?.filterButton.isHidden == false },
                           perform: { [weak self] in self?.showFilterMenu() })
        shortcuts.register(SearchCallFileShortcuts.retryFiles, isInScope: inTab, isEnabled: { [weak self] in
            if case .failed? = self?.model.content { return true }
            return false
        }, perform: { [weak self] in self?.model.refresh() })
    }

    /// The selected item whose context menu would be offered now.
    fileprivate var selectedEntry: GalleryEntry? {
        guard let index = grid.selectionIndexPaths.first?.item, shownEntries.indices.contains(index) else {
            return nil
        }
        return shownEntries[index]
    }

    /// Opens the selected item.
    private func openSelection() {
        guard let index = grid.selectionIndexPaths.first?.item, shownEntries.indices.contains(index) else {
            return
        }
        actions.open(shownEntries, index)
    }

    /// Opens the tab's items from `entry`.
    private func open(_ entry: GalleryEntry) {
        guard reveal(entry), let index = shownEntries.firstIndex(where: { $0.id == entry.id }) else {
            return
        }
        actions.open(shownEntries, index)
    }

    /// Every listed item may be dragged out.
    package func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        indexPaths.allSatisfy { shownEntries.indices.contains($0.item) }
    }

    /// What a drag of the item at `indexPath` carries: a promise of its original, which fetches and decrypts nothing
    /// until a drop asks for the file (DESIGN.md 3.26.3).
    package func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> (any NSPasteboardWriting)? {
        guard shownEntries.indices.contains(indexPath.item) else {
            return nil
        }
        return FilesFilePromise(entry: shownEntries[indexPath.item], write: actions.writeFile)
    }

    /// The promise a drag of the item at `index` carries, as the grid asks for it when a drag starts (tests play the
    /// drop's side of it, with no drag session).
    package func dragPromise(at index: Int) -> FilesFilePromise? {
        collectionView(grid, pasteboardWriterForItemAt: IndexPath(item: index, section: 0)) as? FilesFilePromise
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
        actions.open(shownEntries, index)
    }
}

/// What the Files tab's items ask of the window.
package struct FilesTabActions {
    /// Quick Look over the items from the one at an index.
    package var open: ([GalleryEntry], Int) -> Void
    /// The Share submenu over the original (DESIGN.md 3.26.3), whose file is fetched and decrypted only when a service
    /// asks for it; nil where the window cannot share it.
    package var shareItem: (GalleryEntry) -> NSMenuItem?
    /// Save… the original.
    package var save: (GalleryEntry) -> Void
    /// Forward… the message.
    package var forward: (GalleryEntry) -> Void
    /// Show the message in the conversation.
    package var show: (GalleryEntry) -> Void
    /// Copy the picture to the pasteboard.
    package var copyImage: (GalleryEntry) -> Void
    /// Copy the message's permalink to the pasteboard.
    package var copyLink: (GalleryEntry) -> Void
    /// Whether any conversation qualifies for Forward… now.
    package var canForward: () -> Bool
    /// Writes the original at a place a drop named (dragging out, DESIGN.md 3.26.3), decrypted for an encrypted room
    /// with no decrypted copy left behind; called only when the drop asks for the file.
    package var writeFile: FileWriter

    /// Actions from their parts.
    package init(
        open: @escaping ([GalleryEntry], Int) -> Void, shareItem: @escaping (GalleryEntry) -> NSMenuItem?, save: @escaping (GalleryEntry) -> Void,
        forward: @escaping (GalleryEntry) -> Void,
        show: @escaping (GalleryEntry) -> Void, copyImage: @escaping (GalleryEntry) -> Void, copyLink: @escaping (GalleryEntry) -> Void,
        canForward: @escaping () -> Bool, writeFile: @escaping FileWriter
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
    }
}

/// A menu item's entry and action.
final class FilesMenuPick: NSObject {
    /// The entry.
    let entry: GalleryEntry
    /// The action.
    let action: FilesMenuAction

    /// A pick of `action` on `entry`.
    init(entry: GalleryEntry, action: FilesMenuAction) {
        self.entry = entry
        self.action = action
    }
}

/// Where the Files tab is in choosing its first segment (C-404).
enum FilesTabOpening {
    /// Showing Photos & Videos, its first read not yet ended.
    case photosAndVideos
    /// Photos & Videos was empty; Documents is being read, not yet drawn. Answers up to the count are the old segment's.
    case lookingAtDocuments(after: Int)
    /// The first segment is chosen, by the tab or the person.
    case settled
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

/// An entry of the Files tab the grid has not loaded, as VoiceOver reaches it (`FilesTabViewController.itemElements()`):
/// a button named as the entry's item reads it, placed where the grid lays the item out, pressed to scroll to the entry
/// and open it, with the item's menu actions. `NSAccessibilityElement` is not main-actor isolated, so neither is this
/// subclass; assistive applications call it on the main thread, where it reaches the tab.
nonisolated final class FilesItemElement: NSAccessibilityElement {
    /// The tab.
    private weak var tab: FilesTabViewController?
    /// The entry.
    let entry: GalleryEntry

    /// The stand-in of `entry` in `tab`, a child of `parent`, the grid's area.
    @MainActor
    init(tab: FilesTabViewController, entry: GalleryEntry, parent: NSView) {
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
