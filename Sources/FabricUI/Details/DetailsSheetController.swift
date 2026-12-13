package import AppKit
package import FabricComponents
internal import FabricCore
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
    package let aboutScroll = DetailsScrollView(document: DetailsCardDocument(), alwaysOverlay: true)
    /// The About tab's cards.
    package private(set) var aboutCards: [DetailsCardView] = []
    /// Schedules the departure of a confirmation the About tab shows ("Link copied") on the window's clock.
    package var schedule: DetailsDepartureSchedule? {
        didSet { aboutCards.forEach { $0.schedule = schedule } }
    }
    /// The Members tab.
    package let members: DetailsMembersView
    /// The room's ID under the About tab's cards, and its copy button, as Slack's Channel ID line.
    private let footnote = FlippedContainerView()
    /// The footnote's words.
    private let footnoteLabel = detailsLabel("", font: DetailsType.meta, selectable: true)
    /// Copies the room's ID.
    package let copyRoomID = ContentButton(glyph: SlackComposerGlyph.detailsCopy.image(side: DetailsHeaderTokens.copyGlyph), label: L10n.detailsCopyRoomID(), ink: .detailsFootnote)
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
        let frame = CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetMaxHeight)
        let container = DetailsPaneSurface(frame: frame) { native in
            let appearance = DesignAppearance(native)
            return (FabricColor.resolved(.cardBackground, in: appearance).color, FabricColor.resolved(.detailsBody, in: appearance).color)
        }
        container.edge = { native in
            (FabricColor.resolved(.detailsEdge, in: DesignAppearance(native)).color, AppKitConfirmationLayout.radius)
        }
        container.onLayout = { [weak self] in self?.layoutParts() }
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
        footnote.addSubview(footnoteLabel)
        footnote.addSubview(copyRoomID)
        copyRoomID.slackTooltip = SlackTooltip(L10n.detailsCopyRoomID(), placement: .above)
        copyRoomID.target = self
        copyRoomID.action = #selector(copyRoomIDClicked(_:))
        buildAbout()
        showTab()
    }

    /// The footnote's copy button.
    @objc private func copyRoomIDClicked(_ sender: Any?) {
        command(.copyRoomID)
    }

    /// Whether `content` is a space's.
    private static func isSpace(_ content: DetailsSheetContent) -> Bool {
        if case .space = content.kind {
            return true
        }
        return false
    }

    /// The window `makeWindow` made, which follows its parent's height (`follow(parent:)`).
    private weak var sheetWindow: SheetWindow?
    /// The parent's resizes the sheet follows.
    private var parentResize: NotificationObservation?

    /// Fits the sheet inside the parent while it shows. The tab's body scrolls inside the fitted frame.
    package func follow(parent: NSWindow) {
        parentResize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: parent, delivery: .duringPost) {
            [weak self, weak parent] in
            guard let self, let parent else { return }
            self.fit(to: parent.frame.size)
        }
        fit(to: parent.frame.size)
    }

    /// Keeps the close control inside the parent at its narrowest size.
    private func fit(to parent: NSSize) {
        // A centred dialog is fitted by its window (`SheetWindow.centeredSize`).
        guard sheetWindow?.centeredSize == nil else { return }
        let width = min(DetailsMetrics.sheetWidth, max(1, parent.width - 2 * SheetShellMetrics.parentMargin))
        let size = NSSize(width: width, height: DetailsMetrics.sheetHeight(windowHeight: parent.height))
        guard let sheetWindow, sheetWindow.contentView?.frame.size != size else { return }
        sheetWindow.setContentSize(size)
    }

    /// The sheet's window, sized for a window `windowHeight` tall: what `beginSheet` attaches, and what renders draw.
    package func makeWindow(windowHeight: CGFloat) -> SheetWindow {
        let window = SheetWindow(
            contentRect: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetHeight(windowHeight: windowHeight)),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.presentsAtOnce = true
        window.centeredSize = CGSize(width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetMaxHeight)
        window.centeredInsets = DetailsMetrics.dialogInsets
        window.scrimRole = .detailsScrim
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.contentViewController = self
        window.setContentSize(NSSize(width: DetailsMetrics.sheetWidth, height: DetailsMetrics.sheetHeight(windowHeight: windowHeight)))
        sheetWindow = window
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
        focusFind()
    }

    /// A sheet opening on Members puts the caret in Find people.
    override package func viewDidAppear() {
        super.viewDidAppear()
        focusFind()
    }

    /// Members puts the caret in Find people, as Slack's does.
    private func focusFind() {
        guard selectedTab == .members, pages.isEmpty, let window = unsafe view.window else {
            return
        }
        window.makeFirstResponder(members.findField)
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
        aboutCards = content.about.map { card in
            if let index = unused.firstIndex(where: { $0.card == card }) {
                return unused.remove(at: index)
            }
            let view = DetailsCardView(card: card) { [weak self] command in self?.handle(command) }
            view.schedule = schedule
            return view
        }
        // AppKit reads the document in subview order. Appending a changed card
        // put the name and topic after Leave, and the footer before every card.
        let ordered: [NSView] = aboutCards + [footnote]
        if let document = aboutScroll.documentView, !document.subviews.elementsEqual(ordered, by: { $0 === $1 }) {
            document.subviews = ordered
        }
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
        if let surface = view as? DetailsPaneSurface {
            surface.bodyTop = headerHeight
            surface.tinted = pages.isEmpty && selectedTab != .members
        }
        let shown = content.footnote != nil
        footnote.isHidden = !shown
        footnoteLabel.stringValue = content.footnote.map { L10n.detailsRoomID(id: $0) } ?? ""
        footnoteLabel.textColor = FabricColor.resolved(.detailsFootnote, in: DesignAppearance(view.effectiveAppearance)).color
        footnoteLabel.sizeToFit()
        // Slack's line sits under the last card, its words in line with the cards' text.
        let lead = DetailsMetrics.rowInset - 3
        footnoteLabel.frame.origin = CGPoint(x: lead, y: DetailsMetrics.footnoteDrop)
        copyRoomID.frame = CGRect(x: footnoteLabel.frame.maxX - 2, y: footnoteLabel.frame.minY, width: DetailsMetrics.copyTarget, height: footnoteLabel.frame.height)
        (aboutScroll.documentView as? DetailsCardDocument)?.fitSections(
            aboutCards, viewport: aboutScroll.contentSize, columnWidth: aboutScroll.contentSize.width, inset: DetailsMetrics.sideInset,
            placeholder: shown ? footnote : nil, placeholderHeight: shown ? footnoteLabel.frame.maxY : 0)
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
        let scroll = DetailsScrollView(document: body, fittedHeight: body.height(forWidth:), alwaysOverlay: true)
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
package final class DetailsCardsPageView: DetailsScrollView {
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
        super.init(document: DetailsCardDocument())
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

    /// Shared Conversations keeps the first card's room targets and the focus on any retained row.
    package func showConversationCards(_ cards: [DetailsCard], options: DisplayOptions) {
        guard cards != self.cards else { return }
        guard let list = cards.first, let first = cardViews.first, first.card.caption == list.caption else {
            show(cards)
            return
        }
        let inserted = first.showConversationRows(list)
        for card in cardViews.dropFirst() { card.removeFromSuperview() }
        let otherCards = cards.dropFirst().map { DetailsCardView(card: $0, command: command) }
        otherCards.forEach { documentView?.addSubview($0) }
        self.cards = cards
        cardViews = [first] + otherCards
        tile()
        animateConversationInsertions(inserted, in: first, options: options)
    }

    /// Applies the standard row insertion or its reduced-motion fade after the card measures the new rows.
    private func animateConversationInsertions(_ inserted: [DetailsRowView], in card: DetailsCardView, options: DisplayOptions) {
        guard !inserted.isEmpty else { return }
        card.layoutSubtreeIfNeeded()
        for row in inserted {
            guard let layer = row.layer else { continue }
            let animation = FabricMotion.animation(for: .standard, property: .position, options: options)
            if options.motion == .reduced {
                animation.fromValue = 0
                animation.toValue = 1
            } else {
                let end = layer.position
                let start = CGPoint(x: end.x, y: end.y + row.frame.height / 2)
                animation.fromValue = NSValue(point: start)
                animation.toValue = NSValue(point: end)
            }
            layer.add(animation, forKey: animation.keyPath)
        }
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
        let row = SkeletonView.detailsRow(width: width)
        documentView?.addSubview(row)
        loadingRow = row
    }

    /// Lays the cards out at the clip view's width, top to bottom.
    override package func tile() {
        super.tile()
        let width = contentSize.width
        let cardWidth = max(width - 2 * inset, 0)
        if let loadingRow, loadingRow.frame.width != cardWidth {
            installLoadingRow(width: cardWidth)
        }
        let height = loadingRow?.shapes.map(\.frame.maxY).max() ?? 0
        (documentView as? DetailsCardDocument)?.fitSections(
            cardViews, viewport: contentSize, columnWidth: width, inset: inset, placeholder: loadingRow, placeholderHeight: height)
    }
}

extension SkeletonView {
    /// The sheet's C38 loading row with a 32 pt block and the 210 pt and 420 pt bars sized to the current column.
    static func detailsRow(width: CGFloat) -> SkeletonView {
        let tokens = MetricToken.skeleton.numbers
        let left = DetailsMetrics.rowInset
        let block = transcriptBlock
        let text = left + block + FabricMetric[.avatarToText]
        let available = max(width - text - left, 0)
        let bars = transcriptBarWidths.prefix(DetailsMetrics.loadingBars).enumerated().map { index, length in
            SkeletonShape.bar(origin: CGPoint(x: text, y: CGFloat(index) * (tokens[0] + tokens[1])), width: min(available, length))
        }
        let shapes: [SkeletonShape] = [.block(origin: CGPoint(x: left, y: 0), side: block)] + bars
        let row = SkeletonView(shapes: shapes, surface: .card, frame: CGRect(x: 0, y: 0, width: width, height: block))
        row.hideFromVoiceOver(because: .loading)
        return row
    }
}
