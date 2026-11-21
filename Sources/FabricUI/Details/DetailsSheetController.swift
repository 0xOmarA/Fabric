package import AppKit
internal import FabricStrings

/// The details sheet of a room, group or space (DESIGN.md 3.13.2, C39): a window-modal sheet 560 pt wide and
/// min(640 pt, the window's height minus 80 pt) tall, at least 400 pt, with Slack's modal anatomy inside. The fixed
/// header (title, pills, tabs) stays while the body scrolls under it: the About tab's cards, the Members table, or the
/// Settings tab's form. Pages (the person page and the others) push inside it, with the back button in the title row.
///
/// ```swift
/// let sheet = DetailsSheetController(content: content, settings: settingsForm) { command in window.handleDetails(command) }
/// sheet.showMembers(members)
/// window.beginSheet(sheet.makeWindow(windowHeight: window.frame.height))
/// ```
package final class DetailsSheetController: NSViewController, NSMenuItemValidation {
    /// What the sheet shows.
    package private(set) var content: DetailsSheetContent
    /// The selected tab.
    package private(set) var selectedTab: DetailsTab
    /// The pages pushed, innermost last: each its title and its body.
    package private(set) var pages: [DetailsPage] = []
    /// The fixed header.
    package let header: DetailsSheetHeaderView
    /// The About tab's scroll view.
    package let aboutScroll = NSScrollView()
    /// The About tab's cards.
    package private(set) var aboutCards: [DetailsCardView] = []
    /// Schedules the departure of a confirmation the About tab shows ("Link copied") on the window's clock.
    package var schedule: DetailsDepartureSchedule? {
        didSet { aboutCards.forEach { $0.schedule = schedule } }
    }
    /// The Members tab.
    package let members: DetailsMembersView
    /// Hands the header's and the Members tab's commands to the sheet.
    private let relay: DetailsSheetRelay
    /// The Settings tab's form, if the sheet has one.
    package let settings: NSViewController?
    /// What the sheet's controls ask the window to do.
    private let command: @MainActor (DetailsCommand) -> Void

    /// A sheet of `content` on `tab`, its Settings tab holding `settings`, its controls sending `command`. `.back` is
    /// handled here; everything else goes to `command`.
    package init(
        content: DetailsSheetContent, tab: DetailsTab = .about, settings: NSViewController?, command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        self.content = content
        let selected = content.tabs.contains(tab) ? tab : .about
        selectedTab = selected
        self.settings = settings
        self.command = command
        let relay = DetailsSheetRelay()
        self.relay = relay
        header = DetailsSheetHeaderView(mode: .tabs(content, selected: selected), command: relay.handle, chose: relay.choose)
        members = DetailsMembersView(command: relay.handle)
        super.init(nibName: nil, bundle: nil)
        relay.sheet = self
        nameSheet()
    }

    /// Titles the controller, and so the sheet's window, by what the sheet shows: the page pushed on top (a person,
    /// Encryption…), else the room or person the sheet is about. The title names the sheet for VoiceOver (`SheetWindow`).
    private func nameSheet() {
        title = pages.last?.title ?? content.title
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The sheet's container, the header over the body.
    override package func loadView() {
        let container = DetailsSheetView(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetMaxHeight))
        container.onLayout = { [weak self] in self?.layoutParts() }
        aboutScroll.hasVerticalScroller = true
        aboutScroll.drawsBackground = false
        aboutScroll.documentView = DetailsBodyView()
        container.addSubview(aboutScroll)
        container.addSubview(members)
        if let settings {
            addChild(settings)
            container.addSubview(settings.view)
        }
        container.addSubview(header)
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        container.setAccessibilityLabel(Self.isSpace(content) ? L10n.detailsSpaceSheetLabel() : L10n.detailsSheetLabel())
        view = container
        buildAbout()
        showTab()
    }

    /// Whether `content` is a space's.
    private static func isSpace(_ content: DetailsSheetContent) -> Bool {
        if case .space = content.kind {
            return true
        }
        return false
    }

    /// The sheet's window, sized for a window `windowHeight` tall: what `beginSheet` attaches, and what renders draw.
    package func makeWindow(windowHeight: CGFloat) -> SheetWindow {
        let window = SheetWindow(
            contentRect: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetHeight(windowHeight: windowHeight)),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.contentViewController = self
        window.setContentSize(NSSize(width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetHeight(windowHeight: windowHeight)))
        return window
    }

    /// Shows `content`, keeping the selected tab where it remains.
    package func show(_ content: DetailsSheetContent) {
        self.content = content
        nameSheet()
        if !content.tabs.contains(selectedTab) {
            selectedTab = .about
        }
        guard isViewLoaded else {
            return
        }
        if pages.isEmpty {
            header.apply(.tabs(content, selected: selectedTab))
        }
        buildAbout()
        showTab()
    }

    /// Shows the Members tab's rows.
    package func showMembers(_ rows: DetailsMembersContent) {
        members.show(rows)
    }

    /// Chooses `tab`.
    package func select(_ tab: DetailsTab) {
        guard content.tabs.contains(tab) else {
            return
        }
        selectedTab = tab
        guard isViewLoaded else {
            return
        }
        header.apply(.tabs(content, selected: tab))
        showTab()
    }

    /// Pushes `page` (the person page, Encryption…): the title row shows its back button and title, the body the page.
    package func push(_ page: DetailsPage) {
        pages.last?.body.isHidden = true
        pages.append(page)
        view.addSubview(page.body, positioned: .below, relativeTo: header)
        header.apply(.page(title: page.title))
        nameSheet()
        showTab()
    }

    /// Returns to what pushed the innermost page (⌘[ or the back button).
    package func pop() {
        guard let page = pages.popLast() else {
            return
        }
        page.body.removeFromSuperview()
        nameSheet()
        if let previous = pages.last {
            previous.body.isHidden = false
            header.apply(.page(title: previous.title))
        } else {
            header.apply(.tabs(content, selected: selectedTab))
        }
        showTab()
    }

    /// Handles a command of the sheet's controls: back here, the rest by the window.
    package func handle(_ action: DetailsCommand) {
        switch action {
        case .back: pop()
        default: command(action)
        }
    }

    /// Escape closes the sheet.
    override package func cancelOperation(_ sender: Any?) {
        command(.close)
    }

    /// ⌘[ goes back from a page.
    @objc package func goBack(_ sender: Any?) {
        pop()
    }

    /// Conversation › Back ⌘[ reaches the sheet while it is key: enabled while a page is pushed, so it is disabled on a
    /// tab, where there is nothing to go back to, instead of enabled and doing nothing. Other items are left to the
    /// sheet's other responders.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(goBack(_:)) else {
            return true
        }
        return !pages.isEmpty
    }

    /// Builds the About tab's cards. A card the new content holds unchanged keeps its view, so a refresh of the details
    /// (a presence report, a member joining) leaves its rows' hover, keyboard focus and "Link copied" where they are;
    /// only the cards that changed are made again.
    private func buildAbout() {
        var unused = aboutCards
        var made: [DetailsCardView] = []
        aboutCards = content.about.map { card in
            if let index = unused.firstIndex(where: { $0.card == card }) {
                return unused.remove(at: index)
            }
            let view = DetailsCardView(card: card) { [weak self] command in self?.handle(command) }
            view.schedule = schedule
            made.append(view)
            return view
        }
        unused.forEach { $0.removeFromSuperview() }
        made.forEach { aboutScroll.documentView?.addSubview($0) }
        view.needsLayout = true
    }

    /// Shows the selected tab's body, or the innermost page.
    private func showTab() {
        let page = !pages.isEmpty
        aboutScroll.isHidden = page || selectedTab != .about
        members.isHidden = page || selectedTab != .members
        settings?.view.isHidden = page || selectedTab != .settings
        view.needsLayout = true
    }

    /// The header at the top, the body under it.
    private func layoutParts() {
        let bounds = view.bounds
        let width = bounds.width
        let headerHeight = header.height
        header.frame = CGRect(x: 0, y: 0, width: width, height: headerHeight)
        let body = CGRect(x: 0, y: headerHeight, width: width, height: max(bounds.height - headerHeight, 0))
        aboutScroll.frame = body
        members.frame = body
        // The Settings tab fills the body and scrolls its own cards, which start 16 pt under the hairline as the About
        // tab's do.
        settings?.view.frame = body
        for page in pages {
            page.body.frame = body
        }
        (view as? DetailsSheetView)?.tinted = pages.isEmpty && selectedTab != .members
        let cardWidth = width - 2 * DetailsMetrics.sideInset
        var y = DetailsMetrics.bodyTop
        for (index, card) in aboutCards.enumerated() {
            let height = card.height(forWidth: cardWidth)
            card.frame = CGRect(x: DetailsMetrics.sideInset, y: y, width: cardWidth, height: height)
            y += height + (index < aboutCards.count - 1 ? DetailsMetrics.cardGap : 0)
        }
        aboutScroll.documentView?.frame = CGRect(x: 0, y: 0, width: aboutScroll.contentSize.width, height: max(y + DetailsMetrics.bodyFoot, aboutScroll.contentSize.height))
    }
}

/// Hands commands from the sheet's parts to the sheet, which the parts are built before.
final class DetailsSheetRelay {
    /// The sheet.
    weak var sheet: DetailsSheetController?

    /// Hands `command` to the sheet.
    func handle(_ command: DetailsCommand) {
        sheet?.handle(command)
    }

    /// Chooses `tab` in the sheet.
    func choose(_ tab: DetailsTab) {
        sheet?.select(tab)
    }
}

/// A page pushed inside the details sheet or the profile panel: its title and its body.
package struct DetailsPage {
    /// The title the title row shows.
    package let title: String
    /// The page's body.
    package let body: NSView
    /// The person page's profile, which the window updates as the person's photo arrives; nil for other pages.
    package let profile: ProfileBodyView?
    /// A page of cards (Encryption, Shared Conversations, Add Conversations…), which the window shows new cards in.
    package let cards: DetailsCardsPageView?

    /// A page titled `title` showing `body`.
    package init(title: String, body: NSView, profile: ProfileBodyView? = nil, cards: DetailsCardsPageView? = nil) {
        self.title = title
        self.body = body
        self.profile = profile
        self.cards = cards
    }

    /// The person page (3.13.3): `profile`'s body in a scroll view, its controls sending `command`.
    @MainActor
    package static func person(_ profile: ProfileContent, command: @escaping @MainActor (DetailsCommand) -> Void) -> DetailsPage {
        let body = ProfileBodyView(content: profile, inset: DetailsMetrics.sideInset, command: command)
        let scroll = DetailsPageScrollView(body: body)
        return DetailsPage(title: L10n.detailsProfile(), body: scroll, profile: body)
    }

    /// A page titled `title` of `cards` with `inset` side insets, their controls sending `command`.
    @MainActor
    package static func cards(
        title: String, cards: [DetailsCard], inset: CGFloat = DetailsMetrics.sideInset, command: @escaping @MainActor (DetailsCommand) -> Void
    ) -> DetailsPage {
        let page = DetailsCardsPageView(cards: cards, inset: inset, command: command)
        return DetailsPage(title: title, body: page, cards: page)
    }
}

/// A page of cards stacked as the About tab stacks them, scrolling under the title row.
package final class DetailsCardsPageView: NSScrollView {
    /// The cards shown.
    package private(set) var cards: [DetailsCard]
    /// Their views.
    package private(set) var cardViews: [DetailsCardView] = []
    /// The skeleton that follows the rows during a longer wait.
    package private(set) var loadingRow: SkeletonView?
    /// The side insets.
    private let inset: CGFloat
    /// What the cards' controls ask.
    private let command: @MainActor (DetailsCommand) -> Void

    /// A page of `cards` with `inset` side insets, whose controls send `command`.
    init(cards: [DetailsCard], inset: CGFloat, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.cards = cards
        self.inset = inset
        self.command = command
        super.init(frame: .zero)
        hasVerticalScroller = true
        drawsBackground = false
        documentView = DetailsBodyView()
        show(cards)
    }

    /// Pages are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `cards` in place of the cards shown.
    package func show(_ cards: [DetailsCard]) {
        self.cards = cards
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = cards.map { DetailsCardView(card: $0, command: command) }
        cardViews.forEach { documentView?.addSubview($0) }
        tile()
    }

    /// Adds or removes the single delayed placeholder below the cards.
    package func showLoadingRow(_ shown: Bool) {
        guard shown != (loadingRow != nil) else {
            return
        }
        if shown {
            installLoadingRow(width: max(contentSize.width - 2 * inset, 0))
        } else {
            loadingRow?.removeFromSuperview()
            loadingRow = nil
        }
        tile()
    }

    /// Fits the common skeleton to this page's current width.
    private func installLoadingRow(width: CGFloat) {
        loadingRow?.removeFromSuperview()
        let tokens = MetricToken.skeleton.numbers
        let left = DetailsMetrics.rowInset
        let block = SkeletonView.transcriptBlock
        let text = left + block + FabricMetric[.avatarToText]
        let available = max(width - text - left, 0)
        let bars = SkeletonView.transcriptBarWidths.prefix(DetailsMetrics.loadingBars).enumerated().map { index, length in
            SkeletonShape.bar(origin: CGPoint(x: text, y: CGFloat(index) * (tokens[0] + tokens[1])), width: min(available, length))
        }
        let shapes: [SkeletonShape] = [.block(origin: CGPoint(x: left, y: 0), side: block)] + bars
        let row = SkeletonView(shapes: shapes, surface: .card, frame: CGRect(x: 0, y: 0, width: width, height: block))
        row.hideFromVoiceOver(because: .loading)
        documentView?.addSubview(row)
        loadingRow = row
    }

    /// Lays the cards out at the clip view's width, top to bottom.
    override package func tile() {
        super.tile()
        let width = contentSize.width
        let cardWidth = max(width - 2 * inset, 0)
        var y = DetailsMetrics.bodyTop
        for (index, card) in cardViews.enumerated() {
            let height = card.height(forWidth: cardWidth)
            card.frame = CGRect(x: inset, y: y, width: cardWidth, height: height)
            y += height + (index < cardViews.count - 1 ? DetailsMetrics.cardGap : 0)
        }
        if let loadingRow, loadingRow.frame.width != cardWidth {
            installLoadingRow(width: cardWidth)
        }
        if let loadingRow {
            let top = y + (cardViews.isEmpty ? 0 : DetailsMetrics.cardGap)
            let height = loadingRow.shapes.map(\.frame.maxY).max() ?? 0
            loadingRow.frame = CGRect(x: inset, y: top, width: cardWidth, height: height)
            y = top + height
        }
        documentView?.frame = CGRect(x: 0, y: 0, width: width, height: max(y + DetailsMetrics.bodyFoot, contentSize.height))
    }
}

/// A page's scroll view: its body as the document, as tall as it needs at the scroll view's width.
final class DetailsPageScrollView: NSScrollView {
    /// The body.
    let body: ProfileBodyView

    /// A scroll view of `body`.
    init(body: ProfileBodyView) {
        self.body = body
        super.init(frame: .zero)
        hasVerticalScroller = true
        drawsBackground = false
        documentView = body
    }

    /// Scroll views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Sizes the body to the clip view's width (the scroll view's less a legacy scroller's), at every change of either.
    override func tile() {
        super.tile()
        let width = contentSize.width
        body.frame = CGRect(x: 0, y: 0, width: width, height: max(body.height(forWidth: width), contentSize.height))
    }
}

/// The details sheet's container: the header's `cardBackground` over the body's tinted ground, so the body's cards
/// stand on it as Slack's modal draws them; laid out by its controller.
final class DetailsSheetView: NSView {
    /// Lays the sheet out.
    var onLayout: (@MainActor () -> Void)?
    /// The body's tint over the card colour.
    private let tint = CALayer()
    /// Whether the body's ground is tinted: the About and Settings tabs' cards stand on it; the Members table and a
    /// page's body sit on the card colour, as Slack's members list and a profile do.
    var tinted = true {
        didSet {
            if tinted != oldValue {
                needsLayout = true
            }
        }
    }

    /// A sheet view.
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(tint)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The controller lays the parts out; the ground follows.
    override func layout() {
        super.layout()
        onLayout?()
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        let headerBottom = subviews.compactMap { $0 as? DetailsSheetHeaderView }.first?.frame.maxY ?? 0
        tint.frame = CGRect(x: 0, y: headerBottom, width: bounds.width, height: max(bounds.height - headerBottom, 0))
        tint.backgroundColor = FabricColor.resolved(.localNoticeFill, in: appearance).color.cgColor
        tint.zPosition = -1
        tint.isHidden = !tinted
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// The About tab's document: top-left coordinates.
final class DetailsBodyView: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
