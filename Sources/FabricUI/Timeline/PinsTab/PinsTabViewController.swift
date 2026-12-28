package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricTextLayout
package import FabricAPI

/// The conversation header's Pins tab (DESIGN.md 3.13.7, 3.7.3): the room's pinned messages inside the card, in place of
/// the message list, in the order of the room's `m.room.pinned_events` list. Each pin is a card across the pane, as
/// Slack's, holding its message drawn by the timeline's own row view (`TimelineRowView`, C40), configured as the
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
package final class PinsTabViewController: ProgrammaticViewController, FrameClient, TabContentWait {
    /// The inset around a message row.
    package static let padding = PinnedMessagesLayout.padding
    package let model: PinnedListModel
    /// What the rows are drawn with.
    private let rows: PinsTabRows
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any Clock<Duration>
    /// Goes to a pinned message in the conversation.
    private let open: (EventId) -> Void
    private let unpin: (EventId) -> Void
    private let copyLink: (EventId) -> Void
    /// Copies a pinned message's text, as the message menu's Copy text does in the transcript.
    private let copyText: (TimelineItem) -> Void
    /// Does a hover bar cell's action on a pinned message, with the cell to anchor a picker to (`PinsTabHoverBar`).
    let act: (TimelineRowAction, TimelineItem, NSView?) -> Void
    /// What the conversation offers on a pinned message, from which the card's menu takes Edit message and Delete message.
    package var offered: (TimelineItem) -> [TimelineRowAction] = { _ in [] }
    /// The item that turns the account's notifications for a message's replies off or on; nil when it cannot be read.
    package var repliesNotificationItem: (EventId) async -> NSMenuItem? = { _ in nil }
    /// Keep reactions subject to the same permissions as the transcript.
    package var rules: RoomCapabilitiesModel?
    package var accountCapabilities: () -> AccountCapabilities = { .member }
    package var react: (RowInteraction, TimelineItem, NSView?) -> Void = { _, _, _ in }
    /// The hovered card's bar.
    let hoverBar = TimelineHoverBar()
    /// The pinned event whose card shows the bar.
    package internal(set) var hoveredPin: EventId?
    /// The loading wait and the text layout jobs.
    private let tasks = ModelTasks()
    /// The shared field, scroller and state overlay.
    private let pane = PinnedMessagesPane(listLabel: L10n.pinsTabList()) { native in
        FabricColor.resolved(.pinsCanvas, in: DesignAppearance(native)).color
    }
    /// "Pinned messages" over the cards, as Slack's.
    private let heading = FormKit.label(L10n.pinsTabHeading(), font: FabricFont.font(.pinsHeading), ink: .pinsHeadingText)
    /// The scroll view around the cards.
    private var scroll: NSScrollView { pane.scroll }
    /// The cards' document view.
    var list: NSView { pane.document }
    /// The cards by pinned event.
    private var cards: [EventId: PinCardView] = [:]
    /// The observation of the cards scrolling, which re-aims the one hover look under a still pointer.
    private var scrollObservation: NotificationObservation?
    /// Where the pointer is, in window coordinates; a test sets it, else the key window's pointer.
    package var pointerSource: (() -> CGPoint?)?
    /// The state shown in place of the list (loading, empty, failed), if any.
    package var stateView: NSView? { pane.state }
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
    /// `clock`; `open` goes to a pin, `unpin` unpins it, `copyLink` copies its link, `copyText` its text, and `act` does
    /// a hover bar cell's action on it.
    package init(
        model: PinnedListModel, rows: PinsTabRows, scheduler: any FrameScheduling, clock: any Clock<Duration>, open: @escaping (EventId) -> Void,
        unpin: @escaping (EventId) -> Void, copyLink: @escaping (EventId) -> Void, copyText: @escaping (TimelineItem) -> Void = { _ in },
        act: @escaping (TimelineRowAction, TimelineItem, NSView?) -> Void = { _, _, _ in }
    ) {
        self.copyText = copyText
        self.act = act
        self.model = model
        self.rows = rows
        self.scheduler = scheduler
        self.clock = clock
        self.open = open
        self.unpin = unpin
        self.copyLink = copyLink
        super.init()
    }

    /// Builds the scroll view and starts following the model.
    override package func loadView() {
        pane.onLayout = { [weak self] bounds in self?.layoutParts(in: bounds) }
        view = pane
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.pointerRested()
        }
        installHoverBar()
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
            _ = rules?.current
            _ = accountCapabilities()
            return model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        applyReadState(content)
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }

    /// Applies the current model read to the cards and their feedback.
    package func applyReadState(_ content: PinnedListContent) {
        switch content {
        case .loading:
            show(pins: [], mayEdit: false)
            showState(loadingShown ? .loading : .waiting)
        case .failed:
            show(pins: [], mayEdit: false)
            showState(.failed)
        case .loaded(let output):
            show(pins: output.pins, mayEdit: output.mayEditPins)
            showState(output.pins.isEmpty ? .empty(mayPin: output.mayEditPins) : .list)
        case .failedKeeping(let output, _):
            show(pins: output.pins, mayEdit: output.mayEditPins)
            showState(.failedRefresh)
        }
        view.needsLayout = true
    }

    /// Makes the cards of `pins`, reusing each pin's card, and drops the cards of pins no longer listed.
    private func show(pins: [PinnedListItem], mayEdit: Bool) {
        let window = FormKit.window(of: list)
        let focused = window?.firstResponder as? PinCardView
        let position = focused.flatMap { card in shownCards.firstIndex { $0 === card } }
        let priorViewport = scroll.documentVisibleRect
        shownPins = pins
        offersUnpin = mayEdit
        var kept: [EventId: PinCardView] = [:]
        var ordered: [NSView] = [heading]
        for pin in pins {
            let card = cards[pin.event] ?? PinCardView()
            kept[pin.event] = card
            card.owner = self
            card.pin = pin
            ordered.append(card)
        }
        // The native key loop and accessibility tree follow subview order, even when every
        // card already exists and the remote change only reorders them.
        ordered.append(hoverBar)
        if !list.subviews.elementsEqual(ordered, by: { $0 === $1 }) {
            list.subviews = ordered
        }
        cards = kept
        if let hoveredPin, kept[hoveredPin] == nil {
            hideHoverBar()
        }
        rows.people?.want(TimelinePeoplePhotos.wanted(by: pins.compactMap(Self.item(of:)), intro: .unknown))
        reconfigureCards()
        startTextLayout()
        guard let position, let focused, let event = focused.pin?.event, cards[event] !== focused else { return }
        // When a pin disappears, keep the keyboard in its slot. If the user has scrolled
        // away, choose the nearest visible card without scrolling back to the old slot.
        view.layoutSubtreeIfNeeded()
        let stops = shownCards.filter(\.canBecomeKeyView)
        if priorViewport.intersects(focused.frame) {
            if !stops.isEmpty { window?.makeFirstResponder(stops[min(position, stops.count - 1)]) }
        } else {
            let visible = scroll.documentVisibleRect
            let inView = stops.filter { visible.contains($0.frame) }
            if let neighbor = focused.frame.maxY <= priorViewport.minY ? inView.first : inView.last {
                window?.makeFirstResponder(neighbor)
            }
        }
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
            let prepared = preparedText(of: item, width: width)
            card.row.configure(
                TimelineRowConfiguration(
                    item: item, prepared: prepared, textHeight: textHeight(of: item, width: width, prepared: prepared),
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
        // The bar follows the card now under the pointer, or goes.
        let under = point.flatMap { point in cards.values.first { !$0.isHidden && $0.bounds.contains($0.convert(point, from: nil)) } }
        if let under, scroll.contentView.bounds.contains(scroll.contentView.convert(point ?? .zero, from: nil)) {
            hoverCard(under)
        } else if !hoverBar.isHidden, point.map({ hoverBar.bounds.contains(hoverBar.convert($0, from: nil)) }) != true {
            hideHoverBar()
        }
        ListPointerLight.rested(at: point, in: scroll) { [cards, scroll] point in
            let clip = scroll.contentView
            guard clip.bounds.contains(clip.convert(point, from: nil)) else {
                return []
            }
            return cards.values.first { $0.bounds.contains($0.convert(point, from: nil)) }?.row.pointerParts ?? []
        }
    }

    /// The lines of `item`'s text a card draws: every one of the transcript's prepared lines, once prepared; a message
    /// is never folded where it is read (DECISIONS "Folding").
    private func preparedText(of item: TimelineItem, width: LayoutWidth) -> PreparedText? {
        rows.textLayout.preparedText(of: item, in: rows.timeline, width: width)
    }

    /// The height of `item`'s text in its card: that of the lines it draws once prepared, the measured height before.
    private func textHeight(of item: TimelineItem, width: LayoutWidth, prepared: PreparedText?) -> Double {
        prepared?.size.height ?? rows.textLayout.textHeight(of: item, in: rows.timeline, width: width) ?? 0
    }

    /// The context the rows are drawn in: no history request, the transcript's names and locale, each time with its day.
    private var rowContext: TimelineRowContext {
        TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: rows.textLayout.mentionNames, locale: rows.locale, capabilities: accountCapabilities(),
            room: rules.map { .read($0.current) } ?? .notRead, today: rows.today.today(), datesTimes: true)
    }

    /// What Unpin's confirmation shows of `event`: as the transcript's `messagePreview(of:)`; nil while it resolves.
    package func messagePreview(of event: EventId) -> MessagePreview? {
        guard let item = shownPins.first(where: { $0.event == event }).flatMap(Self.item(of:)), let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return MessagePreview(
            sender: TimelineText.sender(header.senderLabel).revealForDisplay(), senderID: header.sender.rawValue, time: header.time,
            dated: CardTimeLabel.text(time: header.time, day: header.day, today: rowContext.today, locale: rowContext.locale),
            stamp: CardTimeLabel.stamp(time: header.time, day: header.day, today: rowContext.today, locale: rowContext.locale),
            text: TimelineText.summary(of: item.content, context: rowContext))
    }

    /// The row of a shown pin; nil for one still resolving.
    static func item(of pin: PinnedListItem) -> TimelineItem? {
        if case .shown(_, let item) = pin { item } else { nil }
    }

    /// Preparing the lines also caches their heights. A separate measurement pass would
    /// typeset cold rows twice before the first draw.
    private func startTextLayout() {
        guard !layoutRunning, let width = layoutWidth else {
            return
        }
        let items = shownPins.compactMap(Self.item(of:))
        let layout = rows.textLayout
        let key = rows.timeline
        let unprepared = layout.unprepared(items, in: key, width: width)
        guard !unprepared.isEmpty else {
            return
        }
        layoutRunning = true
        tasks.spawn { [weak self] in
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
        let row = PinnedMessagesLayout.rowWidth(inColumn: column, rowMargins: Self.rowMargins)
        return try? LayoutWidth(points: Double(TimelineRowMetrics.textWidth(inTableOf: row)))
    }

    /// The transcript row's own margins around its avatar and text, which the card's padding stands in for.
    private static let rowMargins = NSEdgeInsets(
        top: TimelineRowMetrics.avatarTop, left: TimelineRowMetrics.leadingInset,
        bottom: TimelineRowMetrics.runBottom, right: TimelineRowMetrics.trailingInset)

    /// The cards' width in a tab `width` wide.
    func columnWidth(in width: CGFloat) -> CGFloat {
        PinnedMessagesLayout.columnWidth(in: width)
    }

    /// Places the scroll view, the state and the cards, top to bottom in the list's order, at the leading side.
    func layoutParts(in bounds: CGRect) {
        let visible = scroll.documentVisibleRect
        let anchor = readingCard(in: visible)
        let offset = (anchor?.frame.minY ?? 0) - visible.minY
        let width = layoutWidth
        let direction = view.userInterfaceLayoutDirection
        var layout = PinnedMessagesLayout(width: bounds.width, rightToLeft: direction == .rightToLeft, rowMargins: Self.rowMargins)
        var frames: [RowFrame] = []
        for pin in shownPins {
            guard let card = cards[pin.event] else {
                continue
            }
            let messageHeight: CGFloat?
            if let item = Self.item(of: pin), let width {
                let prepared = preparedText(of: item, width: width)
                let text = textHeight(of: item, width: width, prepared: prepared)
                let column = CGFloat(width.points)
                let measurement = TimelineRowMetrics.measure(of: item, textHeight: text, textWidth: column, locale: rows.locale)
                // A previous width can already have its lines cached. No new preparation
                // will finish to install them, so restore them alongside the row height.
                if let prepared, card.row.textView.text !== prepared {
                    _ = card.row.reflow(item, prepared: prepared, measurement: measurement, columnWidth: column)
                } else {
                    card.row.setMeasurement(measurement)
                }
                card.row.frame = layout.messageFrame(height: measurement.height)
                card.row.userInterfaceLayoutDirection = direction
                messageHeight = measurement.height
            } else {
                messageHeight = nil
            }
            card.isHidden = Self.item(of: pin) == nil && !loadingShown
            card.frame = layout.append(messageHeight: messageHeight, visible: !card.isHidden)
            if let item = Self.item(of: pin) {
                frames.append(RowFrame(item: item, rect: card.frame))
            }
        }
        list.frame = layout.documentFrame(viewport: scroll.contentSize)
        if let anchor, !anchor.isHidden {
            let top = min(max(anchor.frame.minY - offset, 0), max(list.bounds.height - scroll.contentSize.height, 0))
            if abs(scroll.documentVisibleRect.minY - top) > 0.5 {
                scroll.contentView.scroll(to: NSPoint(x: visible.minX, y: top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        // The label's own padding comes off the inset, so the words start at Slack's.
        let inset = PinnedMessagesLayout.headingInset - 2
        heading.alignment = direction == .rightToLeft ? NSTextAlignment.right : .left
        heading.frame = CGRect(x: inset, y: PinnedMessagesLayout.headingInset, width: max(bounds.width - 2 * inset, 0), height: PinnedMessagesLayout.headingHeight)
        heading.isHidden = shownPins.isEmpty
        if hoveredPin != nil {
            placeHoverBar()
        }
        rows.media.viewportChanged(frames: frames, viewport: list.bounds)
        startTextLayout()
    }

    /// Keep a visible keyboard choice still when an earlier pin grows or disappears. After a
    /// manual scroll away from that choice, follow the first whole card the reader can see.
    private func readingCard(in visible: NSRect) -> PinCardView? {
        if let card = FormKit.window(of: list)?.firstResponder as? PinCardView, card.owner === self,
            card.frame.intersects(visible) { return card }
        guard visible.minY > 0 else { return nil }
        return cards.values.lazy.filter { !$0.isHidden && !$0.frame.isEmpty && visible.contains($0.frame) }.min { $0.frame.minY < $1.frame.minY }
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
        case list
        /// Nothing yet: the first read has not ended and the loading wait has not passed.
        case waiting
        /// Skeleton cards.
        case loading
        /// No displayable pin; the wording follows whether the account may pin.
        case empty(mayPin: Bool)
        /// The first read failed.
        case failed
        /// A refresh failed. Cached cards, including an empty cache, remain beneath the notice.
        case failedRefresh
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
        let coversList = state != .list && state != .failedRefresh
        if state == shownState, (stateView != nil) == coversList {
            return
        }
        shownState = state
        let appearance = DesignAppearance(view.effectiveAppearance)
        let retry = StateAction(title: L10n.pinsTabTryAgain()) { [weak self] in self?.model.refresh() }
        let shown: NSView?
        switch state {
        case .list, .failedRefresh:
            shown = nil
        case .waiting:
            shown = NSView()
        case .loading:
            let skeleton = SkeletonView(shapes: skeletonShapes(), surface: .card, frame: view.bounds)
            skeleton.hideFromVoiceOver()
            shown = skeleton
        case .empty(let mayPin):
            shown = TextStateView(
                title: L10n.pinsTabEmpty(), body: mayPin ? L10n.pinsTabEmptyMayPin() : L10n.pinsTabEmptyBody(), appearance: appearance, emptyTab: true)
        case .failed:
            shown = TextStateView(title: L10n.pinsTabReadFailed(), body: L10n.pinsTabReadFailedBody(), actions: [retry], appearance: appearance)
        }
        let refreshNotice = state == .failedRefresh
            ? makeInlineRetryNotice(sentence: L10n.pinsTabReadFailedBody(), retry: retry, appearance: appearance)
            : nil
        pane.showState(shown)
        pane.showRefreshNotice(refreshNotice)
        mayShowSomething?()
    }

    /// Three skeleton cards' contents: an avatar and two bars each.
    private func skeletonShapes() -> [SkeletonShape] {
        (0..<PinnedMessagesLayout.loadingCardCount).flatMap { Self.placeholderShapes(inListAt: $0) }
    }

    /// Supplies the shared placeholder geometry with the transcript's picture and bar styles.
    static func placeholderShapes(inListAt index: Int? = nil) -> [SkeletonShape] {
        let shapes = PinnedMessagesLayout.skeleton(inListAt: index)
        return [.block(origin: shapes.picture, side: TimelineRowMetrics.avatarSide)]
            + shapes.bars.map { .bar(origin: $0.origin, width: $0.width) }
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
            self.applyReadState(self.model.content)
            self.reconfigureCards()
        }
    }

    /// The card of `event`, while it is listed (tests).
    package func card(of event: EventId) -> PinCardView? {
        cards[event]
    }

    /// The cards in their current display order, including after a remote reorder.
    package var shownCards: [PinCardView] {
        shownPins.compactMap { cards[$0.event] }.filter { !$0.isHidden }
    }

    /// The menu of `event`'s card in Slack's Pins card's groups, drawn as the message menu of the transcript and Threads
    /// is (C-403): Edit message; `follow`, the replies' notifications; Copy link and Copy message; Unpin where the account
    /// may change the list; Delete message.
    package func menu(of event: EventId, follow: NSMenuItem? = nil) -> NSMenu {
        let actions = actions(of: event)
        let performs = Dictionary(actions.map { ($0.action, $0.perform) }, uniquingKeysWith: { first, _ in first })
        let menu = MessageMenu.menu(of: actions.map(\.action)) { performs[$0]?() } ?? NSMenu()
        if let follow {
            MessageMenu.insertReplies(follow, in: menu)
        }
        return menu
    }

    /// Opens `event`'s card menu from `anchor` at `placement` once the replies' notification choice is read, calling
    /// `closed` when it goes; false when there is nothing to offer.
    @discardableResult
    func showMenu(of event: EventId, from anchor: NSView, placement: MenuCard.Placement, closed: @escaping () -> Void = {}) -> Bool {
        guard !actions(of: event).isEmpty else {
            return false
        }
        let notifications = repliesNotificationItem
        tasks.spawn { [weak self, weak anchor] in
            let follow = await notifications(event)
            guard let self, let anchor, self.cards[event] != nil else {
                closed()
                return
            }
            if MenuCard.show(self.menu(of: event, follow: follow), from: anchor, placement: placement, onClose: { _ in closed() }) == nil {
                closed()
            }
        }
        return true
    }

    /// Opens `event`'s card menu as the message menu opens on a secondary click: the menu card with its corner at `point`
    /// of the window. False when there is nothing to offer or `card` has no window.
    @discardableResult
    package func openMenu(of event: EventId, from card: NSView, at point: NSPoint) -> Bool {
        FormKit.window(of: card) != nil && showMenu(of: event, from: card, placement: .at(point))
    }

    /// The actions of `event`'s card, in the menu's order, each with its message-menu action, its title and what it does.
    func actions(of event: EventId) -> [(action: TimelineRowAction, title: String, perform: () -> Void)] {
        var actions: [(action: TimelineRowAction, title: String, perform: () -> Void)] = []
        let item = shownPins.first(where: { $0.event == event }).flatMap(Self.item(of:))
        let offer = item.map(offered) ?? []
        if let item, offer.contains(.edit) {
            actions.append((.edit, MessageMenu.entry(.edit).title, { [weak self] in self?.act(.edit, item, nil) }))
        }
        if let item, case .message = item.content {
            actions.append((.copy, MessageMenu.entry(.copy).title, { [weak self] in self?.copyText(item) }))
        }
        // A pin whose event ID is outside the identifier grammar has no link (`LinkableIdentifier`), so no Copy link.
        if LinkableIdentifier.accepts(event) {
            actions.append((.copyLink, MessageMenu.entry(.copyLink).title, { [weak self] in self?.copyLink(event) }))
        }
        if offersUnpin {
            actions.append((.unpin, MessageMenu.entry(.unpin).title, { [weak self] in self?.unpin(event) }))
        }
        if let item, offer.contains(.delete) {
            actions.append((.delete, MessageMenu.entry(.delete).title, { [weak self] in self?.act(.delete, item, nil) }))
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
    /// Where a card's time reads the current local day from, to name its day.
    package let today: any TranscriptDayReading

    /// Rows of `timeline` drawn with these parts.
    package init(
        timeline: TimelineKey, textLayout: TimelineTextLayout, media: TimelineMediaInterest, people: TimelinePeoplePhotos?, locale: Locale,
        today: any TranscriptDayReading = UnknownTranscriptDay()
    ) {
        self.today = today
        self.timeline = timeline
        self.textLayout = textLayout
        self.media = media
        self.people = people
        self.locale = locale
    }
}

/// The tab owns the hover bar and menu. Its reaction pills behave as they do in the conversation.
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
    /// A reaction stays on the pinned card instead of following its jump to the message.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        switch interaction {
        case .toggleReaction, .addReaction: react(interaction, item, anchor)
        default: break
        }
    }
    /// The card, not its row, shows the bar.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {}
    /// The tab's menu has no receipts.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {}
    /// The card's own menu shows instead.
    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool { false }
    /// The card, not its row, tracks the pointer.
    package func pointerEntered(_ row: TimelineRowView, at point: CGPoint) {}
    /// The card, not its row, tracks the pointer.
    package func pointerLeft(_ row: TimelineRowView, at point: CGPoint) {}
    /// The card, not its row, tracks the pointer.
    package func pointerMoved(in row: TimelineRowView, to point: CGPoint) {}
}

/// One pinned message's card: the row in a rounded, edged card that takes every click, Return and its menu itself,
/// and one element VoiceOver reads as the row reads its message, presses to go to it and offers the card's actions.
/// Each card is one stop of the window's key-view loop (`KeyViewLeaf`: the row's own buttons are not), drawn with the
/// focus ring inside the rounded edge. Arrows move between messages and Return opens the focused one.
package final class PinCardView: KeyViewLeaf {
    weak var owner: PinsTabViewController?
    var pin: PinnedListItem? {
        didSet { needsDisplay = true }
    }
    /// The row drawn inside.
    package let row: TimelineRowView
    /// The card's passive message face.
    private let face: PinnedMessageCard
    /// The element VoiceOver reads and presses.
    package let target = RowPressTarget()
    /// The pointer's tracking area, which shows the tab's hover bar over the card.
    private var pointerTracking: NSTrackingArea?
    /// Whether the card shows a skeleton in place of its row.
    var showsSkeleton = false {
        didSet {
            guard showsSkeleton != oldValue else {
                return
            }
            face.placeholder = showsSkeleton ? makeSkeleton() : nil
        }
    }

    /// A skeleton of an avatar and two bars over the card, under its element, out of what VoiceOver reads.
    private func makeSkeleton() -> SkeletonView {
        let shown = SkeletonView(shapes: PinsTabViewController.placeholderShapes(), surface: .card, frame: bounds)
        shown.hideFromVoiceOver()
        return shown
    }

    /// A card with its row, its edge and its element.
    init() {
        let row = TimelineRowView()
        self.row = row
        face = PinnedMessageCard(message: row) { native in
            let appearance = DesignAppearance(native)
            return (FabricColor.resolved(.pinsCard, in: appearance).color,
                    FabricColor.resolved(.pinsCardEdge, in: appearance).color)
        }
        super.init(frame: .zero)
        focusRingType = .none
        addSubview(face)
        face.hideFromVoiceOver()
        target.install(in: self)
        target.role = .button
        target.focused = { [weak self] in self?.face.focusColour != nil }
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

    /// The message face and its accessible target fill the card.
    override package func layout() {
        super.layout()
        face.frame = bounds
        target.frame = bounds
    }

    /// Tracks the pointer over the card's visible part.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking {
            removeTrackingArea(pointerTracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerTracking = area
    }

    /// A delayed tracking event or a point covered by another card's bar must not move the actions.
    override package func mouseEntered(with event: NSEvent) {
        guard receivesClick(at: event.locationInWindow) else { return }
        owner?.hoverCard(self)
    }

    /// The pointer left the card.
    override package func mouseExited(with event: NSEvent) {
        owner?.pointerLeftCard(self, at: event.locationInWindow)
    }

    /// Only the reaction controls handle their own clicks. Everywhere else opens the message.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else {
            return nil
        }
        if let hit = super.hitTest(point), hit is ReactionPill || hit is AddReactionPill {
            return hit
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

    /// A secondary click (or a Control-click) opens the card's menu as the message menu: the menu card at the click.
    override package func menu(for event: NSEvent) -> NSMenu? {
        guard let pin, case .shown = pin, let owner else {
            return nil
        }
        owner.openMenu(of: pin.event, from: self, at: event.locationInWindow)
        return nil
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

    override package func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        face.focusColour = FabricColor.color(.messageFocusRing)
        // Tab and the arrows can move past the last card in view.
        if !bounds.isEmpty, let scroll = enclosingScrollView, !scroll.documentVisibleRect.contains(frame) {
            revealCard()
        }
        AccessibilityNotificationIsland.post(.focusedUIElementChanged, for: target)
        return true
    }

    private func revealCard() {
        scrollToVisible(bounds.insetBy(dx: 0, dy: -PinnedMessagesLayout.gap / 2))
    }

    override package func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        face.focusColour = nil
        return true
    }

    /// Follow the list's order, skipping cards whose messages have not arrived.
    override package func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
            event.specialKey == .upArrow || event.specialKey == .downArrow
        {
            guard let cards = owner?.shownCards.filter(\.canBecomeKeyView),
                let index = cards.firstIndex(where: { $0 === self }) else { return }
            let next = index + (event.specialKey == .upArrow ? -1 : 1)
            guard cards.indices.contains(next) else { return }
            FormKit.window(of: self)?.makeFirstResponder(cards[next])
            return
        }
        switch event.keyCode {
        case 36, 76:
            if let pin, case .shown = pin {
                // Scrolling by hand can leave the previous keyboard target offscreen.
                if let scroll = enclosingScrollView, !scroll.documentVisibleRect.intersects(frame) {
                    revealCard()
                    return
                }
                owner?.openPin(pin.event)
            }
        default:
            super.keyDown(with: event)
        }
    }
}
