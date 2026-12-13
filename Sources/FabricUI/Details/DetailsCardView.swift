package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
package import FabricRuntime
internal import FabricStrings

/// A read-only label for the details, optionally selectable, truncating at its tail on one line.
@MainActor
func detailsLabel(_ text: String, font: NSFont, lines: Int = 1, selectable: Bool = false) -> NSTextField {
    let field: NSTextField
    if selectable {
        field = lines == 1 ? DetailsSelectableLabel(labelWithString: text) : DetailsSelectableLabel(wrappingLabelWithString: text)
        field.focusRingType = .none
        field.setVoiceOverRole(.staticText)
        if #unavailable(macOS 27) {
            // AppKit can draw selectable, truncated text outside the field on macOS 26.
            field.clipsToBounds = true
        }
    } else {
        field = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
    }
    field.font = font
    field.maximumNumberOfLines = lines
    field.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    field.cell?.truncatesLastVisibleLine = true
    field.isSelectable = selectable
    field.drawsBackground = false
    field.isBordered = false
    if lines != 1 {
        DetailsType.setLined(field, text)
    }
    return field
}

/// A details card (C67, DESIGN.md 3.13.2), as Slack's channel details cards: `cardBackground` with radius 9 and a 1 pt
/// `hairline` edge, its rows in the forms 3.13.2 names, separated by hairlines across the card; an optional caption
/// sits above the card.
///
/// ```swift
/// let view = DetailsCardView(card: card) { command in window.perform(command) }
/// view.frame.size.height = view.height(forWidth: 512)
/// ```
package final class DetailsCardView: DetailsSection {
    /// The card.
    package private(set) var card: DetailsCard
    /// One view per row.
    package private(set) var rowViews: [DetailsRowView]
    /// What any new row asks.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The card's one hover, on the shared tracker (`HoverTracker`, one per container): the pressable row (a disclosure,
    /// an action, a conversation row) or the label row's trailing link a click at the pointer would reach, or none where
    /// anything else takes the click (another control in a row, another card, a sheet or a menu over it).
    package let hover: HoverTracker<DetailsCardHover>
    /// The pointing hand over the hovered row, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()
    /// Schedules the departure of a confirmation a row shows ("Link copied") on the window's clock.
    package var schedule: DetailsDepartureSchedule? {
        didSet { rowViews.forEach { $0.schedule = schedule } }
    }
    /// The clip view's scrolling, followed so a row moving under a still pointer takes the hover.
    private var scrolling: NotificationObservation?
    /// The clip view followed.
    private weak var clip: NSClipView?

    /// A card view of `card`, its controls sending `command`; `clock` paces the hover's trace (the
    /// system's continuous clock unless a caller holds the window's).
    package init(
        card: DetailsCard, clock: any InstantClock = TimeSourceInstantClock(.system),
        command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        hover = HoverTracker(container: .detailsCard, clock: clock)
        self.card = card
        self.command = command
        let rowViews = card.rows.map { DetailsRowView(row: $0, command: command) }
        self.rowViews = rowViews
        let caption = card.caption.map { detailsLabel($0, font: DetailsType.caption) }
        let edge = InsideEdgeLayer()
        super.init(caption: caption, rows: rowViews.map { DetailsSection.Row($0, height: $0.height(forWidth:)) },
                   edgeLayer: edge) { rect, radius, width, colour in
            edge.place(in: rect, radius: radius, width: width, colour: colour)
        }
        hover.element = { [weak self] point in self?.target(at: point) }
        hover.elementKind = { target in
            switch target {
            case .row?: .row
            case .link?: .link
            case nil: .none
            }
        }
        hover.changed = { [weak self] old, new in self?.showHover(from: old, to: new) }
        hover.install(on: self)
    }

    /// Keeps each shared room's live target while a new page or room avatar arrives.
    func showConversationRows(_ next: DetailsCard) -> [DetailsRowView] {
        hover.recompute(.exit)
        let old = rowViews.reduce(into: [DetailsCommand: DetailsRowView]()) { rows, view in
            if case .conversation(let conversation) = view.row { rows[conversation.command] = view }
        }
        var inserted: [DetailsRowView] = []
        rowViews = next.rows.map { row in
            if case .conversation(let conversation) = row, let existing = old[conversation.command], existing.updateConversation(conversation) {
                return existing
            }
            let view = DetailsRowView(row: row, command: command)
            if case .conversation(let conversation) = row, conversation.style == .shared { inserted.append(view) }
            return view
        }
        card = next
        replaceRows(rowViews.map { DetailsSection.Row($0, height: $0.height(forWidth:)) })
        return inserted
    }

    /// The pressable row or the trailing link a click at `point` (window coordinates) would reach: one hit test of the
    /// window.
    private func target(at point: CGPoint) -> DetailsCardHover? {
        guard case .view(let hit) = windowHit(at: point), let index = rowViews.firstIndex(where: { hit.isDescendant(of: $0) }) else {
            return nil
        }
        let row = rowViews[index]
        if row.rowCommand != nil, !(hit is DetailsTopicLink) {
            return .row(index)
        }
        if let link = row.link, hit.isDescendant(of: link) {
            return .link(index)
        }
        return nil
    }

    /// Moves the look from row `old` to row `new`, and the hand with it; the link's own button draws its underline and
    /// hand, and "Link copied" leaves once the pointer leaves the link it confirms.
    private func showHover(from old: DetailsCardHover?, to new: DetailsCardHover?) {
        switch old {
        case .row(let index)? where rowViews.indices.contains(index):
            rowViews[index].showHover(false)
        case .link(let index)? where rowViews.indices.contains(index):
            rowViews[index].pointerOnLink = false
            rowViews[index].dropCopied()
        default:
            break
        }
        if case .link(let index)? = new, rowViews.indices.contains(index) {
            rowViews[index].pointerOnLink = true
        }
        if case .row(let index)? = new, rowViews.indices.contains(index) {
            rowViews[index].showHover(true)
            cursor.follow(.pointingHand)
        } else {
            cursor.leave()
        }
    }

    /// The tracker's area follows the card's visible bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Resolves the section's roles and updates the hover after its rows are placed.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        layoutSection(fill: FabricColor.resolved(.cardBackground, in: appearance).color,
                      rule: FabricColor.resolved(.hairline, in: appearance).color,
                      captionInk: FabricColor.resolved(framed ? .metaText : .bodyText, in: appearance).color)
        hover.recompute(.layout)
    }

    /// The hover follows the clip view the card scrolls in, so a row moving under a still pointer takes the hover.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        follow(enclosingScrollView?.contentView)
    }

    /// Follows `clip`'s scrolling: the tracker decides again on each scroll.
    private func follow(_ clip: NSClipView?) {
        guard clip !== self.clip || (clip != nil && scrolling == nil) else {
            return
        }
        self.clip = clip
        scrolling = nil
        guard let clip else {
            return
        }
        clip.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost) {
            [weak self] in
            self?.hover.recompute(.scroll)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// One row of a details card, drawn in its form (3.13.2): label, switch, disclosure, value, static value, subtitle or
/// action row.
package final class DetailsRowView: DetailsRowFace {
    /// The row.
    package private(set) var row: DetailsRow
    /// What the row's control does.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The trailing link of a label row ("Edit", "Copy link"), or a link row's link (Show More): the shared link button,
    /// underlined while hovered, with the pointing hand.
    package let link: ContentLinkButton?
    /// A button row's small outlined button (Try Again).
    package let button: ContentButton?
    /// The checkbox of a switch row, before its line, as Slack's channel details set a checkbox.
    package let checkbox: DetailsCheckbox?
    /// The select box of the notification level row and of a row of choices, under the row's label.
    package let select: DetailsSelectBox?
    /// The topic's web links, one control each over where the value draws it, in the value's order.
    package let topicLinks: [DetailsTopicLink]
    /// "Link copied" beside Copy link after a click on it, until it leaves.
    package private(set) var copiedBubble: DetailsCopiedBubble?
    /// Schedules "Link copied"'s departure on the window's clock, as the window's toasts are; none keeps it until the
    /// pointer leaves the link.
    package var schedule: DetailsDepartureSchedule?
    /// The departure of the "Link copied" showing.
    private var departure: ToastDeparture?
    /// Whether the pointer is on the trailing link, as the card's hover decides: "Link copied" stays while it is.
    package var pointerOnLink = false
    /// Whether the pointer is over the pressable row where a click reaches it, as its card's hover decides.
    package private(set) var isHovered = false
    /// Whether the mouse is down on the pressable row.
    package private(set) var isPressed = false
    /// The topic links hovered or pressed, by index, which the value underlines.
    private var underlinedLinks: Set<Int> = []
    /// A view of `row` whose control sends `command`.
    package init(row: DetailsRow, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.row = row
        self.command = command
        let title: NSTextField
        var detail: NSTextField?
        var subtitle: NSTextField?
        var symbol: NSImageView?
        var avatar: AvatarView?
        var link: ContentLinkButton?
        var button: ContentButton?
        var checkbox: DetailsCheckbox?
        var select: DetailsSelectBox?
        var placeholder: NSView?
        var topicLinks: [DetailsTopicLink] = []
        switch row {
        case .label(let label):
            title = detailsLabel(label.label, font: DetailsType.label)
            detail = detailsLabel(label.value, font: DetailsType.row, lines: label.linksActive ? 0 : 8)
            if let content = label.avatar {
                let view = AvatarView(side: DetailsMetrics.identityAvatar, surface: .card)
                view.show(content)
                avatar = view
            }
            if let linked = label.link {
                link = ContentLinkButton(title: linked.title, font: DetailsType.link)
            }
            if label.linksActive, !label.isPlaceholder {
                let value = label.value as NSString
                topicLinks = Self.webLinks(in: label.value).map { range, address in
                    DetailsTopicLink(address: address, text: value.substring(with: range))
                }
            }
        case .link(let text, _):
            title = Self.hiddenTitle()
            link = ContentLinkButton(title: text, font: DetailsType.row)
        case .button(let text, _):
            title = Self.hiddenTitle()
            button = ContentButton(title: text, style: .smallOutlined)
        case .toggle(let text, let isOn, let which):
            // Slack's checkbox form (`channel-header/043`): the setting's name in 15 pt Bold, then the checkbox and
            // the sentence saying what it does.
            title = detailsLabel(text, font: DetailsType.label)
            detail = detailsLabel(which.line, font: DetailsType.row, lines: 0)
            checkbox = DetailsCheckbox(isOn: isOn, label: text)
        case .disclosure(let disclosure):
            // Slack's action rows: Bold words after a leading glyph, no chevron.
            title = detailsLabel(disclosure.title, font: DetailsType.label)
            if disclosure.command == .sharedConversations {
                let count = detailsLabel(disclosure.value ?? "", font: DetailsType.row)
                count.isHidden = disclosure.value == nil
                detail = count
                symbol = disclosure.symbol.map { DetailsDisclosureMark(image: FabricSymbol.image(SymbolUse($0, DetailsDisclosureMark.side))) }
            } else {
                detail = disclosure.value.map { detailsLabel($0, font: DetailsType.row) }
                symbol = disclosure.symbol.map { Self.glyph($0) }
            }
            subtitle = disclosure.subtitle.map { detailsLabel($0, font: DetailsType.meta) }
        case .notificationLevel(let text, let level, let menu):
            title = detailsLabel(text, font: DetailsType.label)
            let choices = DetailsNotificationMenuBuilder.menu(menu, current: level, title: level.title)
            choices.removeItem(at: 0)
            select = DetailsSelectBox(choice: level.title, choices: choices, label: text)
        case .staticValue(let glyph, let text, let value):
            // A statement with no value wraps rather than cutting its last word ("…'s identity changed", N28F-11).
            title = detailsLabel(text, font: DetailsType.label, lines: value == nil ? 0 : 1)
            detail = value.map { detailsLabel($0, font: DetailsType.row) }
            symbol = glyph.map { Self.glyph($0) }
        case .action(let text, let glyph, _, _):
            title = detailsLabel(text, font: DetailsType.label)
            symbol = glyph.map { Self.glyph($0) }
        case .choice(let choice):
            title = detailsLabel(choice.title, font: DetailsType.label)
            let choices = NSMenu()
            for (index, item) in choice.items.enumerated() {
                let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                menuItem.tag = index
                menuItem.state = index == choice.chosen ? .on : .off
                choices.addItem(menuItem)
                if index == choice.separatorAfter {
                    choices.addItem(.separator())
                }
            }
            let chosen = choice.items.indices.contains(choice.chosen) ? choice.items[choice.chosen].title : ""
            select = DetailsSelectBox(choice: chosen, choices: choices, label: choice.title)
        case .note(let text):
            title = detailsLabel(text, font: DetailsType.meta, lines: 0)
        case .conversation(let conversation):
            title = detailsLabel(conversation.name, font: conversation.style == .unavailable ? DetailsType.meta : DetailsType.row)
            switch conversation.style {
            case .standard, .shared:
                let view = AvatarView(side: DetailsMetrics.conversationAvatar, surface: .card)
                view.show(conversation.avatar)
                avatar = view
            case .pending:
                title.isHidden = true
                placeholder = Self.sharedConversationPlaceholder()
            case .unavailable:
                break
            }
        }
        self.link = link
        self.button = button
        self.checkbox = checkbox
        self.select = select
        self.topicLinks = topicLinks
        super.init(
            kind: Self.face(of: row), title: title, detail: detail, subtitle: subtitle, symbol: symbol, avatar: avatar,
            link: link, button: button, checkbox: checkbox, select: select, maximumSelectWidth: DetailsSelectBox.maximumWidth,
            checkboxCapCentre: DetailsType.capCentreAboveBaseline(for: DetailsType.row), titleLinkAscender: DetailsType.link.ascender, placeholder: placeholder)
        for (index, topicLink) in topicLinks.enumerated() {
            addSubview(topicLink)
            topicLink.target = self
            topicLink.action = #selector(topicLinkClicked(_:))
            topicLink.lookChanged = { [weak self] in self?.underline(index, $0) }
        }
        if rowCommand != nil {
            wantsLayer = true
        }
        link?.target = self
        link?.action = #selector(linkClicked(_:))
        button?.target = self
        button?.action = #selector(buttonClicked(_:))
        checkbox?.target = self
        checkbox?.action = #selector(toggled(_:))
        for item in select?.choices.items ?? [] where !item.isSeparatorItem {
            item.target = self
            item.action = #selector(levelChosen(_:))
        }
        configureAccessibility()
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Refreshes an existing compact target without removing it from focus or the view tree.
    func updateConversation(_ next: DetailsConversationRow) -> Bool {
        guard case .conversation(let current) = row, current.command == next.command, current.style == next.style else { return false }
        if current != next {
            row = .conversation(next)
            title.stringValue = next.name
            if let picture = subviews.first(where: { $0 is AvatarView }) as? AvatarView {
                picture.show(next.avatar)
            }
            configureAccessibility()
            needsLayout = true
        }
        return true
    }

    /// Refreshes the trailing count without replacing the native focus target.
    func showSharedConversationsCount(_ count: String?) {
        guard case .disclosure(let disclosure) = row, disclosure.command == .sharedConversations, let detail else { return }
        row = .disclosure(DetailsDisclosureRow(symbol: disclosure.symbol, title: disclosure.title, value: count, subtitle: disclosure.subtitle,
                                               command: disclosure.command))
        detail.stringValue = count ?? ""
        detail.isHidden = count == nil
        configureAccessibility()
        needsLayout = true
    }

    /// Chooses the kit's measured face for this row's use.
    private static func face(of row: DetailsRow) -> DetailsRowFace.Kind {
        switch row {
        case .label: .label
        case .link: .link
        case .button: .button
        case .toggle: .toggle
        case .notificationLevel, .choice: .select
        case .note: .note
        case .conversation(let conversation): conversation.style == .standard ? .conversation : .sharedConversation
        case .disclosure, .staticValue, .action: .value
        }
    }

    /// The empty, hidden title of a row whose control carries its words (a link row, a button row).
    private static func hiddenTitle() -> NSTextField {
        let title = detailsLabel("", font: DetailsType.row)
        title.isHidden = true
        return title
    }

    /// The compact placeholder reserves the room picture and name's measured slots.
    private static func sharedConversationPlaceholder() -> SkeletonView {
        let height = CompactListRowVariant.sharedConversation.height
        let bounds = CGRect(x: 0, y: 0, width: DetailsRowMetrics.initialWidth, height: height)
        let row = CompactListRowVariant.sharedConversation.frames(
            in: bounds, role: .entry, hasLeading: true, titleWidth: 0, detailWidth: nil, rtl: false)
        let barHeight = MetricToken.skeleton.numbers[0]
        let shapes: [SkeletonShape] = [
            .block(origin: row.leading.origin, side: row.leading.width),
            .bar(origin: CGPoint(x: row.title.minX, y: (height - barHeight) / 2), width: SkeletonView.transcriptBarWidths[0]),
        ]
        let skeleton = SkeletonView(shapes: shapes, surface: .card, frame: bounds)
        skeleton.clipsToBounds = true
        skeleton.hideFromVoiceOver(because: .loading)
        return skeleton
    }

    /// A 17 pt leading symbol, as Slack's action rows lead with theirs.
    private static func glyph(_ name: SymbolName, pointSize: CGFloat = DetailsRowMetrics.actionSymbol) -> NSImageView {
        DetailsGlyphs.decorativeView(FabricSymbol.image(SymbolUse(name, pointSize)))
    }

    /// VoiceOver: a static row reads as one text, a disclosure and an action as buttons, a subtitle appended to the
    /// label.
    private func configureAccessibility() {
        switch row {
        case .staticValue(_, let text, let value):
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel([text, value].compactMap { $0 }.joined(separator: ", "))
            subviews.forEach { $0.hideFromVoiceOver() }
        case .disclosure(let disclosure):
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel([disclosure.title, disclosure.value, disclosure.subtitle].compactMap { $0 }.joined(separator: ", "))
            subviews.forEach { $0.hideFromVoiceOver() }
        case .action(let text, _, _, let action):
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(text)
            setAccessibilityHelp(action.help)
            toolTip = action.help
            subviews.forEach { $0.hideFromVoiceOver() }
        case .conversation(let conversation):
            guard rowCommand != nil else { return }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(conversation.name)
            subviews.forEach { $0.hideFromVoiceOver() }
        case .label(let label):
            title.hideFromVoiceOver()
            detail?.setVoiceOverLabel("\(label.label), \(label.value)")
            // The links can be reached without reading their adjacent captions.
            if let action = label.link, action.command == .editName || action.command == .editTopic {
                link?.setVoiceOverLabel("\(action.title) \(label.label)")
            }
        case .toggle:
            title.hideFromVoiceOver()
            detail?.hideFromVoiceOver()
            checkbox?.setAccessibilityHelp(detail?.stringValue)
        case .notificationLevel, .choice, .link, .button:
            title.hideFromVoiceOver()
        case .note:
            break
        }
    }

    /// Supplies the display roles and keeps native link targets over the laid-out topic fragments.
    override package func layout() {
        applyColours()
        super.layout()
        if case .label = row {
            placeTopicLinks()
        }
    }

    /// Every colour in the row's appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        func ink(_ role: ColourRole) -> NSColor {
            FabricColor.resolved(role, in: appearance).color
        }
        title.textColor = ink(.bodyText)
        subtitle?.textColor = ink(.metaText)
        symbol?.contentTintColor = ink(.bodyText)
        checkbox?.needsDisplay = true
        switch row {
        case .label(let label):
            let valueInk = label.isPlaceholder ? ink(.metaText) : ink(.bodyText)
            detail?.textColor = valueInk
            if let detail {
                detail.attributedStringValue = value(of: label, in: appearance)
            }
        case .action(_, _, let isDestructive, _):
            // Slack's action rows are in the body's ink ("Change to a public channel"), red where they destroy.
            title.textColor = isDestructive ? ink(.destructive) : ink(.bodyText)
            symbol?.contentTintColor = isDestructive ? ink(.destructive) : ink(.bodyText)
        case .staticValue, .disclosure:
            detail?.textColor = ink(.metaText)
        case .note:
            title.textColor = ink(.metaText)
        case .conversation(let conversation) where conversation.style == .unavailable:
            title.textColor = ink(.metaText)
        case .toggle:
            detail?.textColor = ink(.bodyText)
        case .notificationLevel, .choice, .conversation, .link, .button:
            break
        }
    }

    /// A label row's value in its ink on Slack's 22 pt lines: the topic's links in `link`, the hovered or pressed one
    /// underlined (DESIGN 3.22.2), a room's `#` or padlock first.
    private func value(of label: DetailsLabelRow, in appearance: DesignAppearance) -> NSAttributedString {
        func ink(_ role: ColourRole) -> NSColor {
            FabricColor.resolved(role, in: appearance).color
        }
        let value: NSAttributedString
        if label.linksActive, !label.isPlaceholder {
            let linked = NSMutableAttributedString(
                attributedString: Self.emphasised(Self.linked(label.value, font: DetailsType.row, ink: ink(.bodyText), link: ink(.link)), label.emphasis))
            let ranges = Self.webLinks(in: label.value).map(\.0)
            for index in underlinedLinks where ranges.indices.contains(index) {
                linked.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: ranges[index])
            }
            value = linked
        } else if let glyph = label.valueGlyph {
            value = Self.leading(glyph, value: label.value, ink: ink(.bodyText))
        } else {
            let valueInk = label.isPlaceholder ? ink(.metaText) : ink(.bodyText)
            value = DetailsValueText.make(label.value, font: DetailsType.row, ink: valueInk)
        }
        return DetailsType.lined(value, font: DetailsType.row)
    }

    /// Underlines topic link `index` while it is hovered or pressed, and drops the underline after: the value draws
    /// again, and nothing is laid out.
    private func underline(_ index: Int, _ on: Bool) {
        guard on != underlinedLinks.contains(index), case .label(let label) = row, let detail else {
            return
        }
        if on {
            underlinedLinks.insert(index)
        } else {
            underlinedLinks.remove(index)
        }
        HoverWork.lookChanges += 1
        detail.attributedStringValue = value(of: label, in: DesignAppearance(effectiveAppearance))
    }

    /// `value` after `glyph`, as Slack's "Channel name" sets a channel's `#` or padlock 5 pt before its name: the `#` is
    /// a character kerned 2 pt and a thin space from the name; the padlock, an image, carries the gap itself, since a
    /// kern on an attachment's character draws nothing.
    static func leading(_ glyph: DetailsValueGlyph, value: String, ink: NSColor) -> NSAttributedString {
        DetailsValueText.make(value, prefix: glyph == .number ? .number : .lock, font: DetailsType.row, ink: ink)
    }

    /// How far a label row's link ("Edit") sits under the label's baseline, as Slack's.
    package static let linkBaselineDrop = DetailsRowMetrics.linkBaselineDrop

    /// `value` with each of `emphasis`'s runs in the row's bold or italic face, as Slack sets a topic's bold words; a run
    /// past the value's end is left out.
    static func emphasised(_ value: NSAttributedString, _ emphasis: [DetailsEmphasis]) -> NSAttributedString {
        guard !emphasis.isEmpty else {
            return value
        }
        let string = NSMutableAttributedString(attributedString: value)
        for run in emphasis where run.location >= 0 && run.length > 0 && run.location + run.length <= string.length {
            let font = FabricFont.font(size: DetailsType.row.pointSize, weight: run.bold ? .bold : .regular, design: .standard, slant: run.italic ? .italic : .upright)
            string.addAttribute(.font, value: font, range: NSRange(location: run.location, length: run.length))
        }
        return string
    }

    /// `text` in `ink` with its web addresses in `link`, as Slack draws a topic's links.
    static func linked(_ text: String, font: NSFont, ink: NSColor, link: NSColor) -> NSAttributedString {
        let string = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        for (range, _) in webLinks(in: text) {
            string.addAttribute(.foregroundColor, value: link, range: range)
        }
        return string
    }

    /// The `http` and `https` addresses in `text`, each with its range and its address as written out.
    static func webLinks(in text: String) -> [(NSRange, String)] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        return detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).compactMap { match in
            guard let url = match.url, let scheme = url.scheme, scheme == "https" || scheme == "http" else {
                return nil
            }
            return (match.range, url.absoluteString)
        }
    }

    /// The topic's links where the value draws them, in the row's coordinates, each with its address and its lines: the
    /// value's own attributed string (its 22 pt lines, its bold and italic runs) laid out at the value's width, as the
    /// field draws it, and cut at the field's last shown line. None for a row whose links are not active.
    private var topicLinkLines: [(address: String, rects: [CGRect])] {
        guard case .label(let label) = row, label.linksActive, !label.isPlaceholder, let detail else {
            return []
        }
        let links = Self.webLinks(in: label.value)
        guard !links.isEmpty, detail.bounds.width > 0 else {
            return []
        }
        let storage = NSTextStorage(attributedString: detail.attributedStringValue)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: detail.bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let shown = detail.bounds
        return links.map { range, address in
            // One rectangle per line the link runs over: its glyphs' boxes (each its line's height) joined line by line.
            var lines: [(top: CGFloat, rect: CGRect)] = []
            let first = manager.glyphIndexForCharacter(at: range.location)
            let last = manager.glyphIndexForCharacter(at: range.location + max(range.length - 1, 0))
            for glyph in first...max(first, last) {
                let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                if let index = lines.firstIndex(where: { $0.rect.minY <= box.midY && box.midY <= $0.rect.maxY }) {
                    lines[index].rect = lines[index].rect.union(box)
                } else {
                    lines.append((box.minY, box))
                }
            }
            let rects = lines.map(\.rect).filter { $0.maxY <= shown.maxY + 0.5 }.map { detail.convert($0, to: self) }
            return (address, rects)
        }
    }

    /// The topic's links where they are drawn, in the row's coordinates, each with its address: none for a row whose
    /// links are not active.
    package var linkRects: [(rect: CGRect, address: String)] {
        topicLinkLines.flatMap { link in link.rects.map { (rect: $0, address: link.address) } }
    }

    /// The address of the topic link at `point`, in the row's coordinates; nil off a link.
    package func link(at point: CGPoint) -> String? {
        linkRects.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }?.address
    }

    /// Lays each topic link's control over the lines its link draws on; a link past the value's last shown line hides.
    private func placeTopicLinks() {
        let lines = topicLinkLines
        for (index, control) in topicLinks.enumerated() {
            let rects = lines.indices.contains(index) ? lines[index].rects : []
            control.isHidden = rects.isEmpty
            guard let first = rects.first else {
                continue
            }
            control.frame = rects.dropFirst().reduce(first) { $0.union($1) }.integral
            control.showFragments(local: rects.map { control.convert($0, from: self) }, inParent: rects)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The row shows or drops its hover, as its card's hover decides: `rowHover` on the row, and the pressed fill while
    /// the mouse is down on it (C67's plain look). Only the layer's fill changes: nothing lays out.
    package func showHover(_ on: Bool) {
        guard on != isHovered else {
            return
        }
        isHovered = on
        applyLook()
    }

    /// The state the row draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Fills the row's layer for its state.
    private func applyLook() {
        HoverWork.lookChanges += 1
        let colour = FabricColor.resolved(isPressed ? .rowPressed : .detailsRowHover, in: DesignAppearance(effectiveAppearance)).color
        showFill(lookState == .rest ? nil : colour)
    }

    /// A pressable row (a disclosure, an action, a conversation) is a stop of the key-view loop while Keyboard Navigation
    /// is on, as the window's buttons are (3.13.18).
    override package var acceptsFirstResponder: Bool {
        rowCommand != nil && ShellWindow.keyboardNavigation(for: self)
    }

    /// See `acceptsFirstResponder`.
    override package var canBecomeKeyView: Bool {
        rowCommand != nil && !isHiddenOrHasHiddenAncestor && ShellWindow.keyboardNavigation(for: self)
    }

    /// Space and Return press a focused pressable row.
    override package func keyDown(with event: NSEvent) {
        if let action = rowCommand, let key = event.charactersIgnoringModifiers, [" ", "\r", "\u{3}"].contains(key) {
            command(action)
            return
        }
        super.keyDown(with: event)
    }

    /// The mouse went down on a pressable row: it shows pressed until the mouse comes up.
    override package func mouseDown(with event: NSEvent) {
        guard rowCommand != nil else {
            super.mouseDown(with: event)
            return
        }
        isPressed = true
        applyLook()
    }

    /// A click on a disclosure, action or conversation row sends its command when the mouse comes up over it; a static
    /// row does nothing.
    override package func mouseUp(with event: NSEvent) {
        guard let action = rowCommand else {
            super.mouseUp(with: event)
            return
        }
        let wasPressed = isPressed
        isPressed = false
        applyLook()
        if wasPressed, bounds.contains(convert(event.locationInWindow, from: nil)) {
            command(action)
        }
    }

    /// VoiceOver's press on a disclosure or action row: answered first, the command sent on the next turn of the main
    /// queue. A command that opens a sheet whose field takes the keyboard (Report conversation…'s reason) inside the press
    /// made AppKit answer the client AXError -25205, VoiceOver's "failed", in some runs although the sheet opened (B12).
    /// The command is held, not the row, which the details may rebuild before the turn comes.
    override package func accessibilityPerformPress() -> Bool {
        guard let action = rowCommand else {
            return false
        }
        let command = command
        DispatchQueue.main.async {
            command(action)
        }
        return true
    }

    /// The command a click on the row sends: a disclosure's page or an action.
    package var rowCommand: DetailsCommand? {
        switch row {
        case .disclosure(let disclosure): disclosure.command
        case .action(_, _, _, let action): action
        case .conversation(let conversation):
            conversation.style == .standard || conversation.style == .shared ? conversation.command : nil
        case .label(let label): label.link.flatMap { $0.command == .copyLink ? nil : $0.command }
        case .toggle, .notificationLevel, .staticValue, .choice, .note, .link, .button: nil
        }
    }

    /// The label row's link or the link row's: its command; Copy link then shows "Link copied" beside it.
    @objc private func linkClicked(_ sender: NSButton) {
        let linked: DetailsCommand? =
            switch row {
            case .label(let label): label.link?.command
            case .link(_, let action): action
            default: nil
            }
        guard let linked else {
            return
        }
        command(linked)
        if linked == .copyLink {
            showCopied()
        }
    }

    /// The button row's button.
    @objc private func buttonClicked(_ sender: NSButton) {
        if case .button(_, let action) = row {
            command(action)
        }
    }

    /// A topic link: opens its address, as a clicked link of a message opens.
    @objc private func topicLinkClicked(_ sender: DetailsTopicLink) {
        command(.openLink(sender.address))
    }

    /// Shows "Link copied" (C70's words for Copy Link) before the link, as Slack confirms a copied link beside it
    /// (`channel-header/040`), and announces it to VoiceOver; a second copy replaces the first. It leaves after C70's
    /// `ToastView.onScreen` on the window's clock (`schedule`), staying while the pointer is on the link as a toast stays
    /// under the pointer, and at once when the pointer leaves the link. It shows in the sheet, where the copy happened:
    /// C70's toast sits over the conversation card, which the sheet covers.
    private func showCopied() {
        dropCopied()
        guard let link else {
            return
        }
        let bubble = DetailsCopiedBubble(text: L10n.designToastLinkCopied())
        let size = bubble.fittingSize
        bubble.frame = CGRect(x: link.frame.minX - InlineCopyConfirmationMetrics.gap - size.width, y: (link.frame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        addSubview(bubble)
        copiedBubble = bubble
        SystemAccessibilityPoster().announce(bubble.text, priority: .medium, from: link)
        departure = schedule?(ToastView.onScreen) { [weak self, weak bubble] in
            guard let self, let bubble, self.copiedBubble === bubble else {
                return
            }
            self.departure = nil
            if !self.pointerOnLink {
                self.dropCopied()
            }
        }
    }

    /// "Link copied" leaves: its time is up, or the pointer left the link it confirms.
    package func dropCopied() {
        departure?.cancel()
        departure = nil
        copiedBubble?.removeFromSuperview()
        copiedBubble = nil
    }

    /// The checkbox turned.
    @objc private func toggled(_ sender: DetailsCheckbox) {
        if case .toggle(_, _, let which) = row {
            command(.toggle(which, sender.isOn))
        }
    }

    /// A notification level, or an item of a row of choices, was chosen.
    @objc private func levelChosen(_ sender: NSMenuItem) {
        switch row {
        case .notificationLevel(_, _, let menu) where menu.levels.indices.contains(sender.tag):
            command(.notificationLevel(menu.levels[sender.tag]))
        case .choice(let choice) where choice.items.indices.contains(sender.tag):
            command(choice.items[sender.tag].command)
        default:
            return
        }
    }
}

/// The notification level menu (3.13.4): two-line items with a leading symbol and a checkmark on the current level.
@MainActor
package enum DetailsNotificationMenuBuilder {
    /// The menu for `menu` with `current` checked; a pull-down's first item is its title, `title`, and a menu popped up
    /// from a button (the header's bell) has none (`nil`). Each level's item is tagged with its index in `menu.levels`.
    package static func menu(_ menu: DetailsNotificationMenu, current: DetailsNotificationLevel, title: String?) -> NSMenu {
        let result = NSMenu()
        if let title {
            let titleItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            titleItem.isHidden = false
            result.addItem(titleItem)
        }
        for (index, level) in menu.levels.enumerated() {
            let item = NSMenuItem(title: Self.title(of: level, in: menu), action: nil, keyEquivalent: "")
            item.subtitle = Self.subtitle(of: level, in: menu)
            item.image = FabricSymbol.image(SymbolUse(Self.symbol(of: level), 13.5))
            item.state = level == current ? .on : .off
            item.tag = index
            result.addItem(item)
        }
        return result
    }

    /// The item's title.
    static func title(of level: DetailsNotificationLevel, in menu: DetailsNotificationMenu) -> String {
        switch level {
        case .defaultLevel(.everyMessage): L10n.detailsUseDefaultEvery()
        case .defaultLevel(.mentionsAndKeywords): L10n.detailsUseDefaultMentions()
        case .everyMessage: L10n.detailsNotifyEvery()
        case .mentionsAndKeywords: L10n.detailsLevelMentions()
        case .hidden: L10n.detailsHideAlerts()
        }
    }

    /// The item's subtitle.
    static func subtitle(of level: DetailsNotificationLevel, in menu: DetailsNotificationMenu) -> String {
        switch level {
        case .defaultLevel: L10n.detailsUseDefaultSubtitle()
        case .everyMessage: L10n.detailsNotifyEverySubtitle()
        case .mentionsAndKeywords: L10n.detailsMentionsSubtitle()
        case .hidden: menu.hideKeepsMentions ? L10n.detailsHideAlertsMentionsSubtitle() : L10n.detailsHideAlertsNothingSubtitle()
        }
    }

    /// The item's symbol: `bell`, `bell.badge`, `at` or `bell.slash`.
    static func symbol(of level: DetailsNotificationLevel) -> SymbolName {
        switch level {
        case .defaultLevel: .bell
        case .everyMessage: .bellBadge
        case .mentionsAndKeywords: .at
        case .hidden: .bellSlash
        }
    }
}

/// Schedules a details confirmation's departure after a duration on the window's clock; returns what cancels it.
package typealias DetailsDepartureSchedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> ToastDeparture

/// What a details card's hover is on: a pressable row, or the trailing link of a label row (Edit, Copy link), by index.
nonisolated package enum DetailsCardHover: Sendable, Hashable {
    /// A disclosure, action or conversation row.
    case row(Int)
    /// A label row's trailing link.
    case link(Int)
}

/// Binds a topic's formatted link to the window's reach policy and destination.
package final class DetailsTopicLink: FragmentLinkControl, PointerHoverable {
    /// The address it opens.
    package let address: String
    /// Tracks only points where the link receives the action.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// Shows the hand over text that opens the link.
    package let pointerHand = PointerHand()

    /// A link to `address`, under the title announced to VoiceOver.
    init(address: String, text: String) {
        self.address = address
        super.init(text: text)
        keyboardNavigation = { [weak self] in
            guard let self else {
                return false
            }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Link controls are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Changes the underline over the link's actual hit region.
    package func pointerHoverChanged(_ hovered: Bool) {
        setFragmentHovered(hovered)
    }
}

/// Supplies Details' spoken confirmation and semantic palette to the compact capsule.
package final class DetailsCopiedBubble: InlineCopyConfirmation {
    /// The words announced when the link was copied.
    package let text: String

    /// A confirmation reading `text`.
    init(text: String) {
        self.text = text
        let label = detailsLabel(text, font: DetailsType.confirmation)
        let edge = InsideEdgeLayer()
        super.init(
            label: label, edge: edge,
            placeEdge: { rect, radius, width, colour in edge.place(in: rect, radius: radius, width: width, colour: colour) }
        ) { native in
            let appearance = DesignAppearance(native)
            return (FabricColor.resolved(.bodyText, in: appearance).color,
                    FabricColor.resolved(.floatingPillOpaque, in: appearance).color,
                    FabricColor.resolved(.hairline, in: appearance).color)
        }
    }

    /// Confirmations are built in code only.
    package required init?(coder: NSCoder) { nil }
}
