package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricTextLayout
package import FabricAPI

/// The conversation header's Pins tab (DESIGN.md 3.13.7, 3.7.3): the room's pinned messages inside the card, in place of
/// the message list, in the order of the room's `m.room.pinned_events` list. Each pin is a card in the card's readable
/// column (at most 820 pt wide, 20 pt side insets, 8 pt apart; radius 10, a 1 pt `resultCardEdge` on `resultCard`, on the
/// header tabs' grey `tabField` as Slack's, `states/071`;
/// 12 pt padding) holding its message drawn by the timeline's own row view (`TimelineRowView`, C40), configured as the
/// transcript configures it: the window's text layout, a picture's thumbnail through the window's media interest, the
/// people's pictures.
///
/// A click on a card, Return on it or VoiceOver's press goes to the message (`open`); its context menu and VoiceOver
/// actions hold Unpin, only while the room's power levels let the account change the list (`PinnedListOutput.mayEditPins`),
/// and Copy Link. Pins still resolving are skeleton cards once the loading wait (150 ms) passed; with no displayable
/// pin the tab shows "No Pinned Messages". Nothing here sends anything another person can see: the model reads the
/// store and fetches events by ID, and the rows report no visibility to the attention publisher.
///
/// ```swift
/// let tab = PinsTabViewController(model: pins, rows: PinsTabRows(...), scheduler: scheduler, clock: clock,
///     open: { event in ... }, unpin: { event in ... }, copyLink: { event in ... })
/// pane.showTabContent(tab)
/// ```
package final class PinsTabViewController: NSViewController, FrameClient, TabContentWait {
    /// The widest the cards' column grows.
    package static let columnWidth: CGFloat = 820
    /// The column's side insets.
    package static let sideInset: CGFloat = 20
    /// The space between cards, and above the first and below the last.
    package static let gap: CGFloat = 8
    /// A card's padding around its row.
    package static let padding: CGFloat = 12
    /// A card's corner radius.
    package static let radius: CGFloat = 10
    /// A skeleton card's height.
    static let skeletonHeight: CGFloat = 64
    /// The most lines of a pinned message's text a card shows (DESIGN.md 3.13.7: one to three lines of the body); the
    /// rest is read by going to the message.
    package static let lineLimit = 3

    /// What the tab shows.
    package let model: PinnedListModel
    /// What the rows are drawn with.
    private let rows: PinsTabRows
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any Clock<Duration>
    /// Goes to a pinned message in the conversation.
    private let open: (EventId) -> Void
    /// Unpins a message.
    private let unpin: (EventId) -> Void
    /// Copies a message's link.
    private let copyLink: (EventId) -> Void
    /// The loading wait and the text layout jobs.
    private let tasks = ModelTasks()
    /// The scroll view around the cards.
    private let scroll = NSScrollView()
    /// The cards' document view.
    private let list = PinsListView()
    /// The cards by pinned event.
    private var cards: [EventId: PinCardView] = [:]
    /// The observation of the cards scrolling, which re-aims the one hover look under a still pointer.
    private var scrollObservation: NotificationObservation?
    /// Where the pointer is, in window coordinates; a test sets it, else the key window's pointer.
    package var pointerSource: (() -> CGPoint?)?
    /// The state shown in place of the list (loading, empty, failed), if any.
    package private(set) var stateView: NSView?
    /// The pins shown, in their order: each card's event.
    package private(set) var shownPins: [PinnedListItem] = []
    /// Whether Unpin is offered.
    package private(set) var offersUnpin = false
    /// Whether the loading wait has passed.
    private var loadingShown = false
    /// Whether a frame is asked for.
    private var frameRequested = false
    /// Whether a text layout job runs.
    private var layoutRunning = false

    /// A tab over `model`, drawing its rows with `rows`, applying at `scheduler`'s frames, timing the loading wait on
    /// `clock`; `open` goes to a pin, `unpin` unpins it and `copyLink` copies its link.
    package init(
        model: PinnedListModel, rows: PinsTabRows, scheduler: any FrameScheduling, clock: any Clock<Duration>, open: @escaping (EventId) -> Void,
        unpin: @escaping (EventId) -> Void, copyLink: @escaping (EventId) -> Void
    ) {
        self.model = model
        self.rows = rows
        self.scheduler = scheduler
        self.clock = clock
        self.open = open
        self.unpin = unpin
        self.copyLink = copyLink
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Builds the scroll view and starts following the model.
    override package func loadView() {
        let root = PinsTabView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        root.owner = self
        root.setAccessibilityElement(false)
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel(L10n.pinsTabList())
        root.addSubview(scroll)
        view = root
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.pointerRested()
        }
        rows.media.onTile = { [weak self] row, tile in
            self?.tileArrived(tile, for: row)
        }
        rows.people?.onPhoto = { [weak self] _ in
            self?.reconfigureCards()
        }
        requestFrame()
        scheduleLoadingState()
    }

    /// Lets go of the pictures once the tab leaves the window.
    override package func viewDidDisappear() {
        super.viewDidDisappear()
        rows.media.releaseAll()
        rows.people?.releaseAll()
    }

    /// Applies the model's pins.
    package func frame(_ tick: FrameTick) {
        frameRequested = false
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        apply(content)
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }

    /// Shows `content`: the list, or the state in its place.
    private func apply(_ content: PinnedListContent) {
        switch content {
        case .loading:
            show(pins: [], mayEdit: false)
            showState(loadingShown ? .loading : .waiting)
        case .failed:
            show(pins: [], mayEdit: false)
            showState(.failed)
        case .loaded(let output), .failedKeeping(let output, _):
            show(pins: output.pins, mayEdit: output.mayEditPins)
            showState(output.pins.isEmpty ? .empty(mayPin: output.mayEditPins) : .list)
        }
        view.needsLayout = true
    }

    /// Makes the cards of `pins`, reusing each pin's card, and drops the cards of pins no longer listed.
    private func show(pins: [PinnedListItem], mayEdit: Bool) {
        shownPins = pins
        offersUnpin = mayEdit
        var kept: [EventId: PinCardView] = [:]
        for pin in pins {
            let card = cards[pin.event] ?? makeCard(for: pin.event)
            kept[pin.event] = card
            card.pin = pin
        }
        for (event, card) in cards where kept[event] == nil {
            card.removeFromSuperview()
        }
        cards = kept
        rows.people?.want(TimelinePeoplePhotos.wanted(by: pins.compactMap(Self.item(of:)), intro: .unknown))
        reconfigureCards()
        startTextLayout()
    }

    /// A card for `event`, in the list.
    private func makeCard(for event: EventId) -> PinCardView {
        let card = PinCardView()
        card.owner = self
        list.addSubview(card)
        return card
    }

    /// Configures every card's row from what is measured and prepared now.
    private func reconfigureCards() {
        guard let width = layoutWidth else {
            return
        }
        for pin in shownPins {
            guard let card = cards[pin.event] else {
                continue
            }
            card.showsSkeleton = Self.item(of: pin) == nil && loadingShown
            guard let item = Self.item(of: pin) else {
                card.row.isHidden = true
                continue
            }
            card.row.isHidden = false
            card.row.configure(
                TimelineRowConfiguration(
                    item: item, prepared: preparedText(of: item, width: width), textHeight: textHeight(of: item, width: width),
                    image: rows.media.image(for: item.id), context: rowContext, handler: self, photos: rows.people?.images ?? [:]))
        }
        view.needsLayout = true
    }

    /// The cards moved under a pointer that may not have (a scroll): the one hover look in the cards (a sender's name,
    /// a link card) follows where the pointer is now (`ListPointerLight`).
    private func pointerRested() {
        let point: CGPoint?
        if let pointerSource {
            point = pointerSource()
        } else if let window = FormKit.window(of: view), window.isKeyWindow {
            point = window.mouseLocationOutsideOfEventStream
        } else {
            point = nil
        }
        ListPointerLight.rested(at: point, in: scroll) { [cards, scroll] point in
            let clip = scroll.contentView
            guard clip.bounds.contains(clip.convert(point, from: nil)) else {
                return []
            }
            return cards.values.first { $0.bounds.contains($0.convert(point, from: nil)) }?.row.pointerParts ?? []
        }
    }

    /// The lines of `item`'s text a card draws: the first `lineLimit` of the transcript's prepared lines, once prepared.
    private func preparedText(of item: TimelineItem, width: LayoutWidth) -> PreparedText? {
        rows.textLayout.preparedText(of: item, in: rows.timeline, width: width)?.limited(toLines: Self.lineLimit)
    }

    /// The height of `item`'s text in its card: that of the lines it draws once prepared, the measured height before.
    private func textHeight(of item: TimelineItem, width: LayoutWidth) -> Double {
        preparedText(of: item, width: width)?.size.height ?? rows.textLayout.textHeight(of: item, in: rows.timeline, width: width) ?? 0
    }

    /// The context the rows are drawn in: no history request, the transcript's names and locale.
    private var rowContext: TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: rows.textLayout.mentionNames, locale: rows.locale)
    }

    /// The row of a shown pin; nil for one still resolving.
    static func item(of pin: PinnedListItem) -> TimelineItem? {
        if case .shown(_, let item) = pin { item } else { nil }
    }

    /// Measures and typesets the shown rows' text off the main actor, then draws the rows again.
    private func startTextLayout() {
        guard !layoutRunning, let width = layoutWidth else {
            return
        }
        let items = shownPins.compactMap(Self.item(of:))
        let layout = rows.textLayout
        let key = rows.timeline
        let unmeasured = layout.unmeasured(items, in: key, width: width)
        let unprepared = layout.unprepared(items, in: key, width: width)
        guard !unmeasured.isEmpty || !unprepared.isEmpty else {
            return
        }
        layoutRunning = true
        tasks.spawn { [weak self] in
            await layout.measure(unmeasured, in: key)
            await layout.prepare(unprepared, in: key)
            guard let self else {
                return
            }
            self.layoutRunning = false
            self.reconfigureCards()
            self.startTextLayout()
        }
    }

    /// The text column's width of the rows, once the tab has a width.
    var layoutWidth: LayoutWidth? {
        let column = columnWidth(in: view.bounds.width)
        guard column > 2 * Self.padding else {
            return nil
        }
        return try? LayoutWidth(points: Double(TimelineRowMetrics.textWidth(inTableOf: column - 2 * Self.padding)))
    }

    /// The cards' width in a tab `width` wide.
    func columnWidth(in width: CGFloat) -> CGFloat {
        max(min(width - 2 * Self.sideInset, Self.columnWidth), 0)
    }

    /// Places the scroll view, the state and the cards, top to bottom in the list's order, at the leading side.
    func layoutParts(in bounds: CGRect) {
        scroll.frame = bounds
        stateView?.frame = bounds
        let column = columnWidth(in: bounds.width)
        let rowWidth = max(column - 2 * Self.padding, 0)
        let width = layoutWidth
        let rightToLeft = view.userInterfaceLayoutDirection == .rightToLeft
        let x = rightToLeft ? bounds.width - Self.sideInset - column : Self.sideInset
        var y = Self.gap * 2
        var frames: [RowFrame] = []
        for pin in shownPins {
            guard let card = cards[pin.event] else {
                continue
            }
            let height: CGFloat
            if let item = Self.item(of: pin), let width {
                let text = textHeight(of: item, width: width)
                let measurement = TimelineRowMetrics.measure(of: item, textHeight: text, textWidth: CGFloat(width.points), locale: rows.locale)
                card.row.setMeasurement(measurement)
                let rowHeight = measurement.height
                card.row.frame = CGRect(x: Self.padding, y: Self.padding, width: rowWidth, height: rowHeight)
                card.row.userInterfaceLayoutDirection = view.userInterfaceLayoutDirection
                height = rowHeight + 2 * Self.padding
            } else {
                height = Self.skeletonHeight
            }
            card.isHidden = Self.item(of: pin) == nil && !loadingShown
            card.frame = CGRect(x: x, y: y, width: column, height: height)
            if !card.isHidden {
                y = card.frame.maxY + Self.gap
            }
            if let item = Self.item(of: pin) {
                frames.append(RowFrame(item: item, rect: card.frame))
            }
        }
        list.frame = CGRect(x: 0, y: 0, width: max(scroll.contentSize.width, 0), height: max(y + Self.gap, scroll.contentSize.height))
        rows.media.viewportChanged(frames: frames, viewport: list.bounds)
        startTextLayout()
    }

    /// A picture row's tile changed (its picture arrived, Load, or why not): the card of its row shows it.
    private func tileArrived(_ tile: MediaTileState, for row: TimelineRowID) {
        guard case .item(.event(let event)) = row, let card = cards[event] else {
            return
        }
        let preview: CGImage? =
            if let item = card.row.item, case .media(let message) = item.content { rows.media.preview(for: row, of: message) } else { nil }
        card.row.showTile(MediaTileShown(tile, preview: preview))
    }

    /// What the tab shows in place of the list.
    private enum TabState: Equatable {
        /// The list.
        case list
        /// Nothing yet: the first read has not ended and the loading wait has not passed.
        case waiting
        /// Skeleton cards.
        case loading
        /// No displayable pin; the wording follows whether the account may pin.
        case empty(mayPin: Bool)
        /// The first read failed.
        case failed
    }

    /// The state shown now (tests compare it).
    private var shownState = TabState.waiting
    /// Called each time the tab may have stopped showing nothing (`TabContentWait`).
    package var mayShowSomething: (() -> Void)?

    /// Whether the tab shows nothing yet: no read ended and the loading wait has not passed (`TabContentWait`).
    package var showsNothingYet: Bool {
        shownState == .waiting
    }

    /// Shows `state` in place of the list.
    private func showState(_ state: TabState) {
        if state == shownState, (stateView != nil) == (state != .list) {
            return
        }
        shownState = state
        stateView?.removeFromSuperview()
        stateView = nil
        let appearance = DesignAppearance(view.effectiveAppearance)
        let shown: NSView?
        switch state {
        case .list:
            shown = nil
        case .waiting:
            shown = NSView()
        case .loading:
            let skeleton = SkeletonView(shapes: skeletonShapes(), surface: .card, frame: view.bounds)
            skeleton.hideFromVoiceOver(because: .loading)
            shown = skeleton
        case .empty(let mayPin):
            // Text only, high on the field, as Slack's empty Pins tab (`states/071`); the words are Fabric's own.
            let empty = TextStateView(title: L10n.pinsTabEmpty(), body: mayPin ? L10n.pinsTabEmptyMayPin() : L10n.pinsTabEmptyBody(), appearance: appearance)
            empty.placement = .highOnTheField
            shown = empty
        case .failed:
            let retry = StateAction(title: L10n.pinsTabTryAgain()) { [weak self] in self?.model.refresh() }
            shown = TextStateView(title: L10n.pinsTabReadFailed(), body: L10n.pinsTabReadFailedBody(), actions: [retry], appearance: appearance)
        }
        scroll.isHidden = shown != nil
        if let shown {
            view.addSubview(shown)
            stateView = shown
        }
        mayShowSomething?()
    }

    /// Three skeleton cards' contents: an avatar and two bars each.
    private func skeletonShapes() -> [SkeletonShape] {
        let x = Self.sideInset + Self.padding
        return (0..<3).flatMap { index -> [SkeletonShape] in
            let top = Self.gap * 2 + CGFloat(index) * (Self.skeletonHeight + Self.gap) + Self.padding
            return [
                .block(origin: CGPoint(x: x, y: top), side: TimelineRowMetrics.avatarSide),
                .bar(origin: CGPoint(x: x + 48, y: top + 6), width: 160), .bar(origin: CGPoint(x: x + 48, y: top + 22), width: 260),
            ]
        }
    }

    /// Shows skeletons once the loading wait passed (C38: nothing for 150 ms).
    private func scheduleLoadingState() {
        let clock = clock
        tasks.spawn { [weak self] in
            try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))
            guard let self else {
                return
            }
            self.loadingShown = true
            self.apply(self.model.content)
            self.reconfigureCards()
        }
    }

    /// The card of `event`, while it is listed (tests).
    package func card(of event: EventId) -> PinCardView? {
        cards[event]
    }

    /// The cards in their shown order (tests).
    package var shownCards: [PinCardView] {
        shownPins.compactMap { cards[$0.event] }.filter { !$0.isHidden }
    }

    /// The menu of `event`'s card: Unpin where the account may change the list, then Copy Link.
    package func menu(of event: EventId) -> NSMenu {
        let menu = NSMenu()
        for action in actions(of: event) {
            let item = NSMenuItem(title: action.title, action: #selector(PinMenuTarget.choose(_:)), keyEquivalent: "")
            let target = PinMenuTarget(action.perform)
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        return menu
    }

    /// The actions of `event`'s card, in the menu's order.
    func actions(of event: EventId) -> [(title: String, perform: () -> Void)] {
        var actions: [(title: String, perform: () -> Void)] = []
        if offersUnpin {
            actions.append((L10n.pinsTabUnpin(), { [weak self] in self?.unpin(event) }))
        }
        // A pin whose event ID is outside the identifier grammar has no link (`LinkableIdentifier`), so no Copy Link.
        if LinkableIdentifier.accepts(event) {
            actions.append((L10n.actionCopyLink(), { [weak self] in self?.copyLink(event) }))
        }
        return actions
    }

    /// Goes to `event` in the conversation.
    func openPin(_ event: EventId) {
        open(event)
    }
}

/// What the Pins tab draws its rows with: the transcript's own parts.
package struct PinsTabRows {
    /// The conversation's timeline, which keys the text layout's caches.
    package let timeline: TimelineKey
    /// The window's text layout, shared with the transcript.
    package let textLayout: TimelineTextLayout
    /// The media interest of the tab's rows: a picture's thumbnail.
    package let media: TimelineMediaInterest
    /// The people's pictures, when shown.
    package let people: TimelinePeoplePhotos?
    /// The locale times and lists are formatted in.
    package let locale: Locale

    /// Rows of `timeline` drawn with these parts.
    package init(timeline: TimelineKey, textLayout: TimelineTextLayout, media: TimelineMediaInterest, people: TimelinePeoplePhotos?, locale: Locale) {
        self.timeline = timeline
        self.textLayout = textLayout
        self.media = media
        self.people = people
        self.locale = locale
    }
}

/// The rows hand nothing on: a pinned message's card takes every click and menu itself, so no row action, hover or
/// focus change of the transcript happens from here.
extension PinsTabViewController: TimelineRowHandling {
    /// Load or Try Again on a pinned picture's tile.
    package func retryMedia(of item: TimelineItem) {
        rows.media.retry(item.id)
    }

    /// A row action never reaches the tab: its card takes the clicks.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem) {}
    /// Links inside a pinned message are not followed from the tab: a click goes to the message.
    package func open(_ target: RegionTarget) {}
    /// Preview cards are not offered in the tab.
    package func openPreview(_ url: PreviewURL, on item: TimelineItem) {}
    /// Preview cards are not offered in the tab.
    package func hidePreview(_ url: PreviewURL, on item: TimelineItem) {}
    /// The card, not the row, is the element VoiceOver focuses.
    package func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
    /// Reactions and replies are not offered in the tab.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {}
    /// The tab has no hover bar.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {}
    /// The tab's menu has no receipts.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {}
    /// The card's own menu shows instead.
    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool { false }
    /// The tab has no hover bar.
    package func pointerEntered(_ row: TimelineRowView, at point: CGPoint) {}
    /// The tab has no hover bar.
    package func pointerLeft(_ row: TimelineRowView, at point: CGPoint) {}
    /// The tab has no hover bar.
    package func pointerMoved(in row: TimelineRowView, to point: CGPoint) {}
}

/// One pinned message's card: the row in a rounded, edged card that takes every click, Return and its menu itself,
/// and one element VoiceOver reads as the row reads its message, presses to go to it and offers the card's actions.
/// Each card is one stop of the window's key-view loop (`KeyViewLeaf`: the row's own buttons are not), drawn with the
/// system focus ring around its rounded edge while it has the keyboard focus, so Tab reaches it and Return goes to the
/// message.
package final class PinCardView: KeyViewLeaf {
    /// The tab.
    weak var owner: PinsTabViewController?
    /// The pin shown.
    var pin: PinnedListItem? {
        didSet { needsDisplay = true }
    }
    /// The row drawn inside.
    package let row = TimelineRowView()
    /// The view around the row, out of what VoiceOver reads: the card's element reads the row.
    private let holder = PinRowHolder()
    /// The element VoiceOver reads and presses.
    package let target = RowPressTarget()
    /// The skeleton of a pin still resolving.
    private var skeleton: SkeletonView?
    /// Whether the card shows a skeleton in place of its row.
    var showsSkeleton = false {
        didSet {
            guard showsSkeleton != oldValue else {
                return
            }
            skeleton?.removeFromSuperview()
            skeleton = nil
            if showsSkeleton {
                skeleton = makeSkeleton()
            }
        }
    }

    /// A skeleton of an avatar and two bars over the card, under its element, out of what VoiceOver reads.
    private func makeSkeleton() -> SkeletonView {
        let inset = PinsTabViewController.padding
        let shapes: [SkeletonShape] = [
            .block(origin: CGPoint(x: inset, y: inset), side: TimelineRowMetrics.avatarSide),
            .bar(origin: CGPoint(x: inset + 48, y: 18), width: 160), .bar(origin: CGPoint(x: inset + 48, y: 34), width: 240),
        ]
        let shown = SkeletonView(shapes: shapes, surface: .card, frame: bounds)
        shown.hideFromVoiceOver(because: .loading)
        addSubview(shown, positioned: .below, relativeTo: target)
        return shown
    }

    /// A card with its row, its edge and its element.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = PinsTabViewController.radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        holder.addSubview(row)
        addSubview(holder)
        holder.hideFromVoiceOver(because: .readByItsCard)
        target.install(in: self)
        target.role = .button
        target.read = { [weak self] in self?.row.accessibilityLabel() }
        target.press = { [weak self] in
            guard let self, let event = self.pin?.event, case .shown = self.pin else {
                return false
            }
            // The message shows on the main queue's next turn, once the press has answered.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.owner?.openPin(event)
                }
            }
            return true
        }
        target.actions = { [weak self] in
            guard let self, let owner = self.owner, let event = self.pin?.event, case .shown = self.pin else {
                return nil
            }
            return owner.actions(of: event).map { action in
                NSAccessibilityCustomAction(name: action.title) {
                    action.perform()
                    return true
                }
            }
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The card's layer draws its own colours.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// The card's fill and edge in the current appearance.
    override package func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.resultCard).cgColor
            layer?.borderColor = FabricColor.color(.resultCardEdge).cgColor
        }
    }

    /// The row and the skeleton fill the card.
    override package func layout() {
        super.layout()
        holder.frame = bounds
        skeleton?.frame = bounds
        target.frame = bounds
    }

    /// Every point of the card is the card's: the row inside takes no click, so a click goes to the message and a
    /// secondary click opens the card's menu.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else {
            return nil
        }
        return self
    }

    /// A click goes to the message.
    override package func mouseUp(with event: NSEvent) {
        guard let pin, case .shown = pin, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        owner?.openPin(pin.event)
    }

    /// The card's menu: Unpin where offered, and Copy Link.
    override package func menu(for event: NSEvent) -> NSMenu? {
        guard let pin, case .shown = pin else {
            return nil
        }
        return owner?.menu(of: pin.event)
    }

    /// The card takes the keyboard focus, so Return goes to the message.
    override package var acceptsFirstResponder: Bool {
        true
    }

    /// A stop of the key-view loop while drawn: a pin still resolving has nothing to go to, so it is passed over.
    override package var canBecomeKeyView: Bool {
        showsMessage() && !isHiddenOrHasHiddenAncestor
    }

    /// Whether the card shows its pinned message, not a skeleton.
    private func showsMessage() -> Bool {
        switch pin {
        case .shown?: true
        default: false
        }
    }

    /// The focus ring follows the card's rounded edge.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PinsTabViewController.radius, yRadius: PinsTabViewController.radius).fill()
    }

    /// The focus ring's extent: the card.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Return and Enter go to the message; every other key goes up the responder chain.
    override package func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            if let pin, case .shown = pin {
                owner?.openPin(pin.event)
            }
        default:
            super.keyDown(with: event)
        }
    }
}

/// The view around a card's row: none of the row's parts is read on its own, as the card's element reads the row.
private final class PinRowHolder: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Nothing inside is read.
    override func accessibilityChildren() -> [Any]? {
        []
    }
}

/// A menu item's action.
private final class PinMenuTarget: NSObject {
    /// What the item does.
    let perform: () -> Void

    /// A target performing `perform`.
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
    }

    /// Performs the item's action.
    @objc func choose(_ sender: NSMenuItem) {
        perform()
    }
}

/// The cards' document view: top-left coordinates.
private final class PinsListView: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}

/// The tab's root view: top-left coordinates, and the controller places the parts.
private final class PinsTabView: TabContentFocusView {
    /// The controller.
    weak var owner: PinsTabViewController?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The header tabs' grey field the white cards lie on (`tabField`, Slack's Pins tab, `states/071`).
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.tabField).setFill()
        dirtyRect.fill()
    }

    /// The field is opaque.
    override var isOpaque: Bool {
        true
    }

    /// Places the parts.
    override func layout() {
        super.layout()
        owner?.layoutParts(in: bounds)
    }
}
