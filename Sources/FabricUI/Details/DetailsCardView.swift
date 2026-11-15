package import AppKit
internal import FabricStrings

/// The details' geometry (DESIGN.md 3.13.2, 3.13.3, 3.13.5), one place for every number the sheet, the panel and their
/// cards lay out by. The numbers are Slack's, measured on its channel details modal (`channel-header/039` at 2x,
/// `channel-header/041`) and its profile pane (`gallery-2026-11/01-desktop-app/slack-product-social-profile`).
nonisolated package enum DetailsMetrics {
    /// The sheet's width: Slack's channel details modal.
    package static let sheetWidth: CGFloat = 580
    /// The sheet's tallest height.
    package static let sheetMaxHeight: CGFloat = 640
    /// The sheet's smallest height.
    package static let sheetMinHeight: CGFloat = 400
    /// What the sheet leaves of the window's height.
    package static let sheetWindowMargin: CGFloat = 80
    /// The sheet's title row, down to the pills: the title and the close centred 36 pt from the top.
    package static let titleRow: CGFloat = 61
    /// The centre of the title and the close button, from the sheet's top.
    package static let titleCentre: CGFloat = 36
    /// The sheet's pills row: the pills themselves.
    package static let pillsRow: CGFloat = 28
    /// The sheet's tab row, its hairline included: the tabs' words centred 27 pt under the pills, the underline on the
    /// hairline.
    package static let tabRow: CGFloat = 44
    /// The sheet's side insets.
    package static let sideInset: CGFloat = 28
    /// The close and back buttons' side.
    package static let closeSide: CGFloat = 28
    /// The close button's centre from the sheet's trailing edge.
    package static let closeCentreInset: CGFloat = 37
    /// The pills' height.
    package static let pillHeight: CGFloat = 28
    /// The pills' corner radius.
    package static let pillRadius: CGFloat = 4
    /// The gap between pills.
    package static let pillGap: CGFloat = 8
    /// The gap between tabs: Slack's 29.5 pt from one tab's last ink to the next's first, less the tab's own padding.
    package static let tabGap: CGFloat = 26.5
    /// The body's first card under the hairline.
    package static let bodyTop: CGFloat = 16
    /// The gap between cards.
    package static let cardGap: CGFloat = 16
    /// The space after the last card.
    package static let bodyFoot: CGFloat = 24
    /// A card's corner radius.
    package static let cardRadius: CGFloat = 9
    /// A row's side insets inside its card.
    package static let rowInset: CGFloat = 20
    /// A label row's smallest height: the label's and the value's 22 pt lines with the padding, Slack's 76 pt between a
    /// card's lines (`channel-header/039`).
    package static let labelRowMinimum: CGFloat = 76
    /// The line a card draws under each row and over its first, which Slack draws outside the rows' 76 pt (its card is
    /// 1 + 76 + 1 pt for one label row, `channel-header/039`).
    package static let cardLine: CGFloat = 1
    /// The space above and below a row's text.
    package static let labelRowPadding: CGFloat = 16
    /// A line of a row's 15 pt text.
    package static let rowLine: CGFloat = 22
    /// Every other row's height: one 22 pt line with the padding, as Slack's Leave channel row.
    package static let row: CGFloat = 54
    /// A subtitle row with one line of subtitle: the title's line, an 18 pt subtitle line and the padding.
    package static let subtitleRowOne: CGFloat = 72
    /// The Name row's avatar.
    package static let identityAvatar: CGFloat = 48
    /// The title row's avatar for a group or a space.
    package static let titleAvatar: CGFloat = 28
    /// A member row and the Add People row.
    package static let memberRow: CGFloat = 60
    /// A group header of the Members tab.
    package static let groupHeader: CGFloat = 28
    /// A member's avatar and the Add People tile.
    package static let memberAvatar: CGFloat = 36
    /// A conversation row's height (Shared Conversations, Add Conversations…).
    package static let conversationRow: CGFloat = 32
    /// A conversation row's avatar.
    package static let conversationAvatar: CGFloat = 20
    /// The member row's hover ⋯ button.
    package static let memberMore: CGFloat = 26
    /// The profile panel's header: Slack's pane title row, with no edge under it.
    package static let panelHeader: CGFloat = 44
    /// The profile panel's title row.
    package static let panelTitleRow: CGFloat = 44
    /// The profile body's side insets.
    package static let panelInset: CGFloat = 14
    /// The profile photo's largest side.
    package static let photoMaximum: CGFloat = 256
    /// What the photo leaves of the panel's width: Slack's photo is the pane's width less 86 pt, at most 256 pt.
    package static let photoMargin: CGFloat = 86
    /// The space above the photo, under the title row.
    package static let photoTop: CGFloat = 10
    /// The profile photo's corner radius: Slack's 8 pt (`people/027`, `people/030`).
    package static let photoRadius: CGFloat = 8
    /// The gap between the profile's identity lines, each on a 22 pt line.
    package static let identityGap: CGFloat = 8
    /// The profile's overflow button's side: square, as tall as the profile's buttons.
    package static let overflowSide: CGFloat = profileButtonHeight
    /// The profile's buttons' height: Slack's profile pane buttons, about 29.5 pt in `people/027` at 2x and 32 pt in the
    /// gallery's profile.
    package static let profileButtonHeight: CGFloat = 30
    /// The profile's buttons' corner radius: Slack's 8 pt (`people/027`: 16 px at 2x).
    package static let profileButtonRadius: CGFloat = 8
    /// How many buttons share the profile's row, the overflow aside: Slack's two (Message and Huddle, `people/033`; Set a
    /// status and View as, the gallery's profile), each about 45 percent of the pane, so a lone button keeps that width.
    package static let profileButtonShares = 2

    /// The sheet's height in a window `windowHeight` tall: min(640, the window's height minus 80), at least 400.
    package static func sheetHeight(windowHeight: CGFloat) -> CGFloat {
        max(sheetMinHeight, min(sheetMaxHeight, windowHeight - sheetWindowMargin))
    }

    /// The sheet's fixed header height: the title row, the pills row where it shows, and the tab row where there are
    /// tabs. Without pills the tabs sit where Slack's sit under its buttons.
    package static func headerHeight(pills: Bool, tabs: Bool) -> CGFloat {
        titleRow + (pills ? pillsRow : 0) + (tabs ? tabRow : 0)
    }
}

/// The details' type (3.13.2, 3.13.3): Slack's, measured on its channel details modal and profile pane, each through
/// `FabricFont` in Lato.
@MainActor
enum DetailsType {
    /// The sheet's title: 22 pt Black, as Slack's modal titles.
    static var title: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// The profile's name: 22 pt Black, as Slack's profile pane names the person (`people/030`: the x-height of
    /// "sieun" against the 18 pt "Profile" gives 22.3 pt).
    static var profileName: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// A label row's label and an action row's words: 15 pt Bold.
    static var label: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A row's title and a label row's value: 15 pt.
    static var row: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
    /// A link, a pill's words and a tab: 13 pt Bold.
    static var link: NSFont { FabricFont.font(size: 13, weight: .bold, design: .standard) }
    /// A profile button's words: 15 pt Bold, as Slack's profile pane's Message (`people/027`).
    static var profileButton: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A tab's count: 13 pt Regular.
    static var count: NSFont { FabricFont.font(size: 13, weight: .regular, design: .standard) }
    /// Subtitles, roles, presence and the context row: 13 pt.
    static var meta: NSFont { FabricFont.font(size: 13, weight: .regular, design: .standard) }
    /// A section's caption: 15 pt Black, as Slack's profile pane heads Contact information.
    static var caption: NSFont { FabricFont.font(size: 15, weight: .black, design: .standard) }
    /// A member's name: 15 pt Bold.
    static var memberName: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// Add People: 15 pt Bold.
    static var addPeople: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A group header: 13 pt Bold.
    static var groupHeader: NSFont { FabricFont.font(size: 13, weight: .bold, design: .standard) }
    /// The profile panel's title: 18 pt Black, as Slack's pane titles.
    static var panelTitle: NSFont { FabricFont.font(size: 18, weight: .black, design: .standard) }
    /// The profile's identity lines: 15 pt.
    static var identity: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
}

/// A one-line label for the details, not selectable, not editable, truncating at its tail.
@MainActor
func detailsLabel(_ text: String, font: NSFont, lines: Int = 1) -> NSTextField {
    let field = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
    field.font = font
    field.maximumNumberOfLines = lines
    field.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    field.cell?.truncatesLastVisibleLine = true
    field.isSelectable = false
    field.drawsBackground = false
    field.isBordered = false
    if lines != 1 {
        DetailsType.setLined(field, text)
    }
    return field
}

extension DetailsType {
    /// Slack's line pitch for wrapped text in `font`: 22 pt for its 15 pt text and 18 pt for its 13 pt, the line heights
    /// its pages give them (1.4667 and 1.3846 of the size); a Description wraps on 22 pt lines (`channel-header/039`).
    static func pitch(of font: NSFont) -> CGFloat {
        (font.pointSize >= 15 ? font.pointSize * 22 / 15 : font.pointSize * 18 / 13).rounded()
    }

    /// The attributes that set text in `font` on Slack's pitch, each line's glyphs centred on its line as Slack's are: a
    /// paragraph of exactly the pitch, and the baseline raised by half of what the pitch leaves of the font's height.
    static func lineAttributes(for font: NSFont) -> [NSAttributedString.Key: Any] {
        let pitch = pitch(of: font)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = pitch
        style.maximumLineHeight = pitch
        style.lineBreakMode = .byWordWrapping
        return [.paragraphStyle: style, .baselineOffset: max((pitch - (font.ascender - font.descender)) / 2, 0)]
    }

    /// `string` set on Slack's pitch for `font`, every run keeping its own attributes.
    static func lined(_ string: NSAttributedString, font: NSFont) -> NSAttributedString {
        let lined = NSMutableAttributedString(attributedString: string)
        lined.addAttributes(lineAttributes(for: font), range: NSRange(location: 0, length: lined.length))
        return lined
    }

    /// Shows `text` in `field` in its font on Slack's pitch; the field's text colour still applies.
    static func setLined(_ field: NSTextField, _ text: String) {
        let font = field.font ?? DetailsType.row
        field.attributedStringValue = lined(NSAttributedString(string: text, attributes: [.font: font]), font: font)
    }
}

/// A details card (C67, DESIGN.md 3.13.2), as Slack's channel details cards: `cardBackground` with radius 9 and a 1 pt
/// `hairline` edge, its rows in the forms 3.13.2 names, separated by hairlines across the card; an optional caption
/// sits above the card.
///
/// ```swift
/// let view = DetailsCardView(card: card) { command in window.perform(command) }
/// view.frame.size.height = view.height(forWidth: 512)
/// ```
package final class DetailsCardView: NSView {
    /// How a card draws: Slack's channel details card, or a section of Slack's profile pane, which draws no surface: a
    /// hairline across the pane above it, its caption in 15 pt Black, and its rows at the pane's inset with no lines
    /// between them.
    package enum Style: Equatable {
        /// A card (the details sheet, the pages).
        case card
        /// A section of the profile pane, its rows `inset` from the pane's edges.
        case section(inset: CGFloat)
    }

    /// The card.
    package let card: DetailsCard
    /// How it draws.
    package let style: Style
    /// One view per row.
    package let rowViews: [DetailsRowView]
    /// The caption over the card.
    private let caption: NSTextField?
    /// The card's surface: its fill, radius and edge.
    private let surface = NSView()
    /// The 1 pt `hairline` edge.
    private let edge = InsideEdgeLayer()
    /// The separators between rows.
    private var separators: [CALayer] = []

    /// A card view of `card` drawn in `style`, its controls sending `command`.
    package init(card: DetailsCard, style: Style = .card, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.card = card
        self.style = style
        rowViews = card.rows.map { DetailsRowView(row: $0, command: command) }
        caption = card.caption.map { detailsLabel($0, font: DetailsType.caption) }
        super.init(frame: CGRect(x: 0, y: 0, width: 512, height: 100))
        if case .section(let inset) = style {
            wantsLayer = true
            rowViews.forEach {
                $0.inset = inset
                $0.ruled = false
            }
        }
        surface.wantsLayer = true
        surface.layer?.cornerRadius = DetailsMetrics.cardRadius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.addSublayer(edge)
        if let caption {
            addSubview(caption)
        }
        addSubview(surface)
        for view in rowViews {
            surface.addSubview(view)
        }
        setAccessibilityElement(false)
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The caption's height and the gap under it; in a section, the 16 pt above the caption too, or 8 pt with none.
    private var captionHeight: CGFloat {
        switch style {
        case .card: caption == nil ? 0 : 22
        case .section: caption == nil ? Self.sectionPadding / 2 : Self.sectionPadding + DetailsMetrics.rowLine
        }
    }

    /// The space a section leaves above its caption.
    private static let sectionPadding: CGFloat = 16

    /// The card's height at `width`: the caption, a card's top edge, then every row's height; a section ends 8 pt under
    /// its last row.
    package func height(forWidth width: CGFloat) -> CGFloat {
        let foot: CGFloat = style == .card ? 0 : Self.sectionPadding / 2
        return captionHeight + topEdge + rowViews.reduce(0) { $0 + $1.height(forWidth: width) } + foot
    }

    /// The card's edge over its first row, which Slack draws outside the row (`channel-header/039`); a section has none.
    private var topEdge: CGFloat {
        style == .card ? DetailsMetrics.cardLine : 0
    }

    /// Lays the caption, the surface and the rows out top to bottom, with a hairline between rows.
    override package func layout() {
        super.layout()
        let width = bounds.width
        if let caption {
            caption.sizeToFit()
            switch style {
            case .card:
                caption.frame = CGRect(x: 0, y: 0, width: width, height: caption.frame.height)
            case .section(let inset):
                let top = Self.sectionPadding + ((DetailsMetrics.rowLine - caption.frame.height) / 2).rounded()
                caption.frame = CGRect(x: inset, y: top, width: max(width - 2 * inset, 0), height: caption.frame.height)
            }
        }
        let foot: CGFloat = style == .card ? 0 : Self.sectionPadding / 2
        surface.frame = CGRect(x: 0, y: captionHeight, width: width, height: max(bounds.height - captionHeight - foot, 0))
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        separators.forEach { $0.removeFromSuperlayer() }
        separators = []
        if case .section = style {
            layoutSection(width: width, appearance: appearance)
            CATransaction.commit()
            caption?.textColor = FabricColor.resolved(.nameText, in: appearance).color
            return
        }
        var y: CGFloat = topEdge
        let flippedHeight = surface.bounds.height
        for (index, view) in rowViews.enumerated() {
            let height = view.height(forWidth: width)
            view.frame = CGRect(x: 0, y: flippedHeight - y - height, width: width, height: height)
            y += height
            if index < rowViews.count - 1 {
                let line = CALayer()
                line.frame = CGRect(x: 0, y: flippedHeight - y, width: width, height: 1)
                line.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
                surface.layer?.addSublayer(line)
                separators.append(line)
            }
        }
        surface.layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        edge.place(in: surface.bounds, radius: DetailsMetrics.cardRadius, width: 1, colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
        CATransaction.commit()
        caption?.textColor = FabricColor.resolved(.metaText, in: appearance).color
    }

    /// A section's rows stacked with no lines between them and no surface, the hairline across its top.
    private func layoutSection(width: CGFloat, appearance: DesignAppearance) {
        var y: CGFloat = 0
        let flippedHeight = surface.bounds.height
        for view in rowViews {
            let height = view.height(forWidth: width)
            view.frame = CGRect(x: 0, y: flippedHeight - y - height, width: width, height: height)
            y += height
        }
        let line = CALayer()
        line.frame = CGRect(x: 0, y: 0, width: width, height: 1)
        line.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
        layer?.addSublayer(line)
        separators.append(line)
        surface.layer?.backgroundColor = nil
        edge.isHidden = true
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// One row of a details card, drawn in its form (3.13.2): label, switch, disclosure, value, static value, subtitle or
/// action row.
package final class DetailsRowView: NSView {
    /// The row.
    package let row: DetailsRow
    /// What the row's control does.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The title, or a label row's label.
    package let title: NSTextField
    /// A label row's value, a trailing value or a subtitle.
    package let detail: NSTextField?
    /// A disclosure's or static row's subtitle.
    package let subtitle: NSTextField?
    /// The leading symbol, if any.
    private let symbol: NSImageView?
    /// The leading avatar of the Name row.
    private let avatar: AvatarView?
    /// The trailing link of a label row.
    package let link: NSButton?
    /// The checkbox of a switch row, before its line, as Slack's channel details set a checkbox.
    package let checkbox: DetailsCheckbox?
    /// The select box of the notification level row and of a row of choices, under the row's label.
    package let select: DetailsSelectBox?
    /// The row's side insets: a card's 20 pt, or the profile's own inset in a section.
    var inset = DetailsMetrics.rowInset {
        didSet { needsLayout = true }
    }
    /// Whether the row sits in a card, which draws its divider or its edge under the row: a label row then keeps its
    /// 76 pt above that line, as Slack's do. A section of the profile pane draws no lines.
    var ruled = true

    /// A view of `row` whose control sends `command`.
    package init(row: DetailsRow, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.row = row
        self.command = command
        var detail: NSTextField?
        var subtitle: NSTextField?
        var symbol: NSImageView?
        var avatar: AvatarView?
        var link: NSButton?
        var checkbox: DetailsCheckbox?
        var select: DetailsSelectBox?
        switch row {
        case .label(let label):
            title = detailsLabel(label.label, font: DetailsType.label)
            detail = detailsLabel(label.value, font: DetailsType.row, lines: 8)
            if let content = label.avatar {
                let view = AvatarView(side: DetailsMetrics.identityAvatar, surface: .card)
                view.show(content)
                avatar = view
            }
            if let linked = label.link {
                let button = NSButton(title: linked.title, target: nil, action: nil)
                button.isBordered = false
                button.setVoiceOverRole(.link)
                link = button
            }
        case .toggle(let text, let isOn, let which):
            // Slack's checkbox form (`channel-header/043`): the setting's name in 15 pt Bold, then the checkbox and
            // the sentence saying what it does.
            title = detailsLabel(text, font: DetailsType.label)
            detail = detailsLabel(which.line, font: DetailsType.row, lines: 0)
            checkbox = DetailsCheckbox(isOn: isOn, label: text)
        case .disclosure(let disclosure):
            // Slack's action rows: Bold words after a leading glyph, no chevron.
            title = detailsLabel(disclosure.title, font: DetailsType.label)
            detail = disclosure.value.map { detailsLabel($0, font: DetailsType.row) }
            subtitle = disclosure.subtitle.map { detailsLabel($0, font: DetailsType.meta) }
            symbol = disclosure.symbol.map { Self.glyph($0) }
        case .notificationLevel(let text, let level, let menu):
            title = detailsLabel(text, font: DetailsType.label)
            let choices = DetailsNotificationMenuBuilder.menu(menu, current: level, title: level.title)
            choices.removeItem(at: 0)
            select = DetailsSelectBox(choice: level.title, choices: choices, label: text)
        case .staticValue(let glyph, let text, let value):
            title = detailsLabel(text, font: DetailsType.label)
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
            title = detailsLabel(conversation.name, font: DetailsType.row)
            let view = AvatarView(side: DetailsMetrics.conversationAvatar, surface: .card)
            view.show(conversation.avatar)
            avatar = view
        }
        self.detail = detail
        self.subtitle = subtitle
        self.symbol = symbol
        self.avatar = avatar
        self.link = link
        self.checkbox = checkbox
        self.select = select
        super.init(frame: CGRect(x: 0, y: 0, width: 512, height: DetailsMetrics.row))
        for view in [avatar, symbol, title, detail, subtitle, link, checkbox, select] as [NSView?] {
            if let view {
                addSubview(view)
            }
        }
        link?.target = self
        link?.action = #selector(linkClicked(_:))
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

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// A 17 pt leading symbol, as Slack's action rows lead with theirs.
    private static func glyph(_ name: SymbolName) -> NSImageView {
        let view = NSImageView()
        view.image = FabricSymbol.image(SymbolUse(name, 17))
        return view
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
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(conversation.name)
            subviews.forEach { $0.hideFromVoiceOver() }
        case .label(let label):
            title.hideFromVoiceOver()
            detail?.setVoiceOverLabel("\(label.label), \(label.value)")
        case .toggle:
            title.hideFromVoiceOver()
            detail?.hideFromVoiceOver()
            checkbox?.setAccessibilityHelp(detail?.stringValue)
        case .notificationLevel, .choice:
            title.hideFromVoiceOver()
        case .note:
            break
        }
    }

    /// The row's height at `width` (3.13.2), as Slack's rows: a label row is its label's 22 pt line over its value's
    /// lines with 16 pt above and below, at least 76 pt and at least its avatar with the same padding, and in a card the
    /// 1 pt line under it; a checkbox row
    /// the same with 20 pt below its sentence; a select row its label's line, 16 pt, the 36 pt box and 16 pt; a subtitle
    /// row is 72 pt; every other row 54 pt.
    package func height(forWidth width: CGFloat) -> CGFloat {
        switch row {
        case .label:
            let textWidth = labelTextWidth(in: width)
            let valueHeight = detail?.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height ?? 0
            let text = DetailsMetrics.labelRowPadding * 2 + DetailsMetrics.rowLine + valueHeight
            let avatarHeight = avatar == nil ? 0 : DetailsMetrics.identityAvatar + 2 * DetailsMetrics.labelRowPadding
            return max(DetailsMetrics.labelRowMinimum, text.rounded(.up), avatarHeight) + (ruled ? DetailsMetrics.cardLine : 0)
        case .toggle:
            let lineHeight = detail?.sizeThatFits(CGSize(width: checkboxTextWidth(in: width), height: .greatestFiniteMagnitude)).height ?? 0
            return (DetailsMetrics.labelRowPadding + DetailsMetrics.rowLine + lineHeight + Self.checkboxFoot).rounded(.up)
        case .notificationLevel, .choice:
            return DetailsMetrics.labelRowPadding * 2 + DetailsMetrics.rowLine + Self.selectGap + DetailsSelectBox.height
        case .disclosure where subtitle != nil:
            return DetailsMetrics.subtitleRowOne
        case .note:
            let textHeight = title.sizeThatFits(CGSize(width: max(width - 2 * inset, 40), height: .greatestFiniteMagnitude)).height
            return (textHeight + 2 * DetailsMetrics.labelRowPadding).rounded(.up)
        case .conversation:
            return DetailsMetrics.conversationRow
        case .disclosure, .staticValue, .action:
            return DetailsMetrics.row
        }
    }

    /// The space under a checkbox row's sentence.
    private static let checkboxFoot: CGFloat = 20
    /// The space between a select row's label and its box.
    private static let selectGap: CGFloat = 16
    /// Where a checkbox row's sentence starts after the checkbox: Slack's 25 pt from the checkbox's leading edge.
    private static let checkboxText: CGFloat = 25

    /// A checkbox row's sentence width.
    private func checkboxTextWidth(in width: CGFloat) -> CGFloat {
        max(width - 2 * inset - Self.checkboxText, 40)
    }

    /// The text column's leading edge: after the avatar or symbol where there is one.
    private var textLeading: CGFloat {
        if case .conversation = row {
            return inset + DetailsMetrics.conversationAvatar + 10
        }
        if avatar != nil {
            return inset + DetailsMetrics.identityAvatar + 12
        }
        if symbol != nil {
            return inset + Self.symbolText
        }
        return inset
    }

    /// Where an action row's words start after its glyph: Slack's 33 pt, the glyph centred 10.5 pt in.
    private static let symbolText: CGFloat = 33

    /// A label row's text width: the row less its insets, its avatar and its link.
    private func labelTextWidth(in width: CGFloat) -> CGFloat {
        let linkWidth = link.map { $0.attributedTitle.size().width.rounded(.up) + 12 } ?? 0
        return max(width - textLeading - inset - linkWidth, 40)
    }

    /// Places the row's parts in its form.
    override package func layout() {
        super.layout()
        applyColours()
        let width = bounds.width
        let height = bounds.height
        let leading = textLeading
        let trailing = width - inset
        switch row {
        case .label:
            let textWidth = labelTextWidth(in: width)
            let line = DetailsMetrics.rowLine
            let labelHeight = title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: leading, y: (DetailsMetrics.labelRowPadding + (line - labelHeight) / 2).rounded(), width: textWidth, height: labelHeight)
            if let detail {
                let valueHeight = detail.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                let top = DetailsMetrics.labelRowPadding + line
                detail.frame = CGRect(x: leading, y: top, width: textWidth, height: valueHeight)
            }
            if let avatar {
                avatar.frame = CGRect(x: inset, y: DetailsMetrics.labelRowPadding, width: DetailsMetrics.identityAvatar, height: DetailsMetrics.identityAvatar)
            }
            if let link {
                // Slack sets "Edit" on a baseline 1 pt under the label's (`channel-header/039`: its ink 2 pt lower than
                // a link centred on the label).
                let size = link.attributedTitle.size()
                let linkHeight = size.height.rounded(.up)
                let baseline = title.frame.minY + (title.font?.ascender ?? 0) + Self.linkBaselineDrop
                let linkAscender = DetailsType.link.ascender
                link.frame = CGRect(
                    x: trailing - size.width.rounded(.up), y: (baseline - linkAscender).rounded(), width: size.width.rounded(.up), height: linkHeight)
            }
        case .toggle:
            let line = DetailsMetrics.rowLine
            let titleHeight = title.sizeThatFits(CGSize(width: width - 2 * inset, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: inset, y: (DetailsMetrics.labelRowPadding + (line - titleHeight) / 2).rounded(), width: width - 2 * inset, height: titleHeight)
            let textWidth = checkboxTextWidth(in: width)
            let top = DetailsMetrics.labelRowPadding + line
            if let detail {
                let lineHeight = detail.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                detail.frame = CGRect(x: inset + Self.checkboxText, y: top, width: textWidth, height: lineHeight)
            }
            let side = DetailsCheckbox.side
            checkbox?.frame = CGRect(x: inset, y: (DetailsMetrics.labelRowPadding + line + (line - side) / 2).rounded(), width: side, height: side)
        case .notificationLevel, .choice:
            let line = DetailsMetrics.rowLine
            title.sizeToFit()
            title.frame = CGRect(
                x: inset, y: (DetailsMetrics.labelRowPadding + (line - title.frame.height) / 2).rounded(), width: min(title.frame.width, width - 2 * inset),
                height: title.frame.height)
            if let select {
                let boxWidth = min(DetailsSelectBox.maximumWidth, width - 2 * inset)
                select.frame = CGRect(x: inset, y: DetailsMetrics.labelRowPadding + line + Self.selectGap, width: boxWidth, height: DetailsSelectBox.height)
            }
        case .note:
            let textWidth = max(width - 2 * inset, 40)
            let textHeight = title.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: inset, y: DetailsMetrics.labelRowPadding, width: textWidth, height: textHeight)
        case .conversation:
            let side = DetailsMetrics.conversationAvatar
            avatar?.frame = CGRect(x: inset, y: ((height - side) / 2).rounded(), width: side, height: side)
            title.sizeToFit()
            title.frame = CGRect(x: leading, y: ((height - title.frame.height) / 2).rounded(), width: max(trailing - leading, 0), height: title.frame.height)
        default:
            var right = trailing
            if let detail {
                detail.sizeToFit()
                let detailWidth = min(detail.frame.width, max(right - leading - 80, 40))
                detail.frame = CGRect(x: right - detailWidth, y: ((height - detail.frame.height) / 2).rounded(), width: detailWidth, height: detail.frame.height)
                right = detail.frame.minX - 12
            }
            if let symbol, let size = symbol.image?.size {
                symbol.frame = CGRect(
                    x: (inset + 10.5 - size.width / 2).rounded(), y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
            }
            title.sizeToFit()
            let titleHeight = title.frame.height
            if let subtitle {
                subtitle.sizeToFit()
                let pair = titleHeight + 2 + subtitle.frame.height
                let top = ((height - pair) / 2).rounded()
                title.frame = CGRect(x: leading, y: top, width: max(right - leading, 0), height: titleHeight)
                subtitle.frame = CGRect(x: leading, y: title.frame.maxY + 2, width: max(right - leading, 0), height: subtitle.frame.height)
                subtitle.toolTip = subtitle.stringValue
            } else {
                title.frame = CGRect(x: leading, y: ((height - titleHeight) / 2).rounded(), width: max(right - leading, 0), height: titleHeight)
            }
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
                // The value in its ink on Slack's 22 pt lines: the topic's links in `link`, a room's `#` or padlock first.
                let value: NSAttributedString
                if label.linksActive, !label.isPlaceholder {
                    value = Self.emphasised(Self.linked(label.value, font: DetailsType.row, ink: ink(.bodyText), link: ink(.link)), label.emphasis)
                } else if let glyph = label.valueGlyph {
                    value = Self.leading(glyph, value: label.value, ink: ink(.bodyText))
                } else {
                    value = NSAttributedString(string: label.value, attributes: [.font: DetailsType.row, .foregroundColor: valueInk])
                }
                detail.attributedStringValue = DetailsType.lined(value, font: DetailsType.row)
            }
            if let link, let linked = label.link {
                link.attributedTitle = NSAttributedString(string: linked.title, attributes: [.font: DetailsType.link, .foregroundColor: ink(.link)])
            }
        case .action(_, _, let isDestructive, _):
            // Slack's action rows are in the body's ink ("Change to a public channel"), red where they destroy.
            title.textColor = isDestructive ? ink(.destructive) : ink(.bodyText)
            symbol?.contentTintColor = isDestructive ? ink(.destructive) : ink(.bodyText)
        case .staticValue, .disclosure:
            detail?.textColor = ink(.metaText)
        case .note:
            title.textColor = ink(.metaText)
        case .toggle:
            detail?.textColor = ink(.bodyText)
        case .notificationLevel, .choice, .conversation:
            break
        }
    }

    /// `value` after `glyph`, as Slack's "Channel name" sets a channel's `#` or padlock 5 pt before its name: the `#` is
    /// a character kerned 2 pt and a thin space from the name; the padlock, an image, carries the gap itself, since a
    /// kern on an attachment's character draws nothing.
    static func leading(_ glyph: DetailsValueGlyph, value: String, ink: NSColor) -> NSAttributedString {
        let font = DetailsType.row
        let string = NSMutableAttributedString()
        switch glyph {
        case .number:
            string.append(NSAttributedString(string: "#", attributes: [.font: font, .foregroundColor: ink]))
            string.append(NSAttributedString(string: "\u{2009}" + value, attributes: [.font: font, .foregroundColor: ink, .kern: 0]))
            string.addAttribute(.kern, value: 2, range: NSRange(location: 0, length: 1))
        case .lock:
            let lock = DetailsGlyphs.filledLock(height: 12)
            let size = CGSize(width: lock.size.width + lockGap, height: lock.size.height)
            let tinted = NSImage(size: size, flipped: false) { _ in
                let rect = CGRect(origin: .zero, size: lock.size)
                lock.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let attachment = NSTextAttachment()
            attachment.image = tinted
            attachment.bounds = CGRect(origin: .zero, size: size)
            string.append(NSAttributedString(attachment: attachment))
            string.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: ink]))
        }
        return string
    }

    /// How far a label row's link ("Edit") sits under the label's baseline, as Slack's.
    package static let linkBaselineDrop: CGFloat = 1

    /// The clear space the padlock's image carries after its ink: with the name's first letter's half point of side
    /// bearing, Slack's 5 pt (`channel-header/043`).
    static let lockGap: CGFloat = 4.5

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

    /// The topic's links where they are drawn, in the row's coordinates, each with its address: none for a row whose
    /// links are not active.
    package var linkRects: [(rect: CGRect, address: String)] {
        guard case .label(let label) = row, label.linksActive, !label.isPlaceholder, let detail else {
            return []
        }
        let links = Self.webLinks(in: label.value)
        guard !links.isEmpty else {
            return []
        }
        let storage = NSTextStorage(attributedString: Self.linked(label.value, font: DetailsType.row, ink: FabricColor.color(.bodyText), link: FabricColor.color(.link)))
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: detail.frame.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return links.flatMap { range, address in
            // One rectangle per line the link runs over: its glyphs' boxes joined line by line.
            var lines: [(top: CGFloat, rect: CGRect)] = []
            let first = manager.glyphIndexForCharacter(at: range.location)
            let last = manager.glyphIndexForCharacter(at: range.location + max(range.length - 1, 0))
            for glyph in first...max(first, last) {
                let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                if let index = lines.firstIndex(where: { $0.top == box.minY }) {
                    lines[index].rect = lines[index].rect.union(box)
                } else {
                    lines.append((box.minY, box))
                }
            }
            return lines.map { (rect: $0.rect.offsetBy(dx: detail.frame.minX, dy: detail.frame.minY), address: address) }
        }
    }

    /// The address of the topic link at `point`, in the row's coordinates; nil off a link.
    package func link(at point: CGPoint) -> String? {
        linkRects.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }?.address
    }

    /// A click on the topic's value is the row's, not its label's, so the row opens the link under it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let detail, hit === detail, case .label(let label) = row, label.linksActive {
            return self
        }
        return hit
    }

    /// The pointing hand over the topic's links.
    override package func resetCursorRects() {
        super.resetCursorRects()
        for link in linkRects {
            addCursorRect(link.rect, cursor: .pointingHand)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// A click on a disclosure or action row sends its command, and one on a topic's link opens the link; a static row
    /// does nothing.
    override package func mouseUp(with event: NSEvent) {
        if let address = link(at: convert(event.locationInWindow, from: nil)) {
            command(.openLink(address))
            return
        }
        guard let action = rowCommand else {
            super.mouseUp(with: event)
            return
        }
        command(action)
    }

    /// VoiceOver's press on a disclosure or action row.
    override package func accessibilityPerformPress() -> Bool {
        guard let action = rowCommand else {
            return false
        }
        command(action)
        return true
    }

    /// The command a click on the row sends: a disclosure's page or an action.
    package var rowCommand: DetailsCommand? {
        switch row {
        case .disclosure(let disclosure): disclosure.command
        case .action(_, _, _, let action): action
        case .conversation(let conversation): conversation.command
        case .label, .toggle, .notificationLevel, .staticValue, .choice, .note: nil
        }
    }

    /// The label row's link.
    @objc private func linkClicked(_ sender: NSButton) {
        if case .label(let label) = row, let linked = label.link {
            command(linked.command)
        }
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
        case .hidden: L10n.detailsHideAlerts()
        }
    }

    /// The item's subtitle.
    static func subtitle(of level: DetailsNotificationLevel, in menu: DetailsNotificationMenu) -> String {
        switch level {
        case .defaultLevel: L10n.detailsUseDefaultSubtitle()
        case .everyMessage: L10n.detailsNotifyEverySubtitle()
        case .hidden: menu.hideKeepsMentions ? L10n.detailsHideAlertsMentionsSubtitle() : L10n.detailsHideAlertsNothingSubtitle()
        }
    }

    /// The item's symbol: `bell`, `bell.badge` or `bell.slash`.
    static func symbol(of level: DetailsNotificationLevel) -> SymbolName {
        switch level {
        case .defaultLevel: .bell
        case .everyMessage: .bellBadge
        case .hidden: .bellSlash
        }
    }
}
