package import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
package import FabricRuntime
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
    package static let closeSide = ProfilePaneHeadingMetrics.controlSide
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
    /// The profile body's side insets.
    package static let panelInset = PersonPictureTokens.profileInset
    /// The profile photo's largest side in DESIGN §3.13.3.
    package static let photoMaximum = PersonPictureTokens.profileMaximum
    /// What the photo leaves of the panel's width.
    package static let photoMargin = PersonPictureTokens.profileMargin
    /// The space above the photo, under the title row.
    package static let photoTop = PersonPictureTokens.profileTop
    /// The profile photo's corner radius (DESIGN 3.13.3).
    package static let photoRadius = PersonPictureTokens.profileRadius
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
    /// The profile's identity lines: 15 pt.
    static var identity: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
}

/// A read-only label for the details, optionally selectable, truncating at its tail on one line.
@MainActor
func detailsLabel(_ text: String, font: NSFont, lines: Int = 1, selectable: Bool = false) -> NSTextField {
    let field: NSTextField
    if selectable {
        field = lines == 1 ? SelectableDetailsLabel(labelWithString: text) : SelectableDetailsLabel(wrappingLabelWithString: text)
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

/// A label that takes pointer focus for selection and leaves the window's key-view loop to its controls.
private final class SelectableDetailsLabel: NSTextField {
    /// Skips the label when the window assigns keyboard focus through the key-view loop.
    override var canBecomeKeyView: Bool { false }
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
        return [.paragraphStyle: style, .baselineOffset: baselineLift(for: font)]
    }

    /// How far the line's attributes raise its glyphs above AppKit's layout baseline.
    private static func baselineLift(for font: NSFont) -> CGFloat {
        max((pitch(of: font) - (font.ascender - font.descender)) / 2, 0)
    }

    /// The distance from AppKit's layout baseline to the middle of a lined label's capital letters.
    static func capCentreAboveBaseline(for font: NSFont) -> CGFloat {
        baselineLift(for: font) + font.capHeight / 2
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

    /// A card view of `card` drawn in `style`, its controls sending `command`; `clock` paces the hover's trace (the
    /// system's continuous clock unless a caller holds the window's).
    package init(
        card: DetailsCard, style: Style = .card, clock: any InstantClock = TimeSourceInstantClock(.system),
        command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        hover = HoverTracker(container: .detailsCard, clock: clock)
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

    /// The pressable row or the trailing link a click at `point` (window coordinates) would reach: one hit test of the
    /// window.
    private func target(at point: CGPoint) -> DetailsCardHover? {
        guard case .view(let hit) = windowHit(at: point), let index = rowViews.firstIndex(where: { hit.isDescendant(of: $0) }) else {
            return nil
        }
        let row = rowViews[index]
        if row.rowCommand != nil {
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
        hover.recompute(.layout)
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
        var link: ContentLinkButton?
        var button: ContentButton?
        var checkbox: DetailsCheckbox?
        var select: DetailsSelectBox?
        var topicLinks: [DetailsTopicLink] = []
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
                symbol = disclosure.symbol.map {
                    DetailsDisclosureMark(image: FabricSymbol.image(SymbolUse($0, DetailsDisclosureMark.side)))
                }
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
        self.button = button
        self.checkbox = checkbox
        self.select = select
        self.topicLinks = topicLinks
        super.init(frame: CGRect(x: 0, y: 0, width: 512, height: DetailsMetrics.row))
        for view in [avatar, symbol, title, detail, subtitle, link, button, checkbox, select] as [NSView?] {
            if let view {
                addSubview(view)
            }
        }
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

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The empty, hidden title of a row whose control carries its words (a link row, a button row).
    private static func hiddenTitle() -> NSTextField {
        let title = detailsLabel("", font: DetailsType.row)
        title.isHidden = true
        return title
    }

    /// Updates the count without replacing the disclosure or its keyboard target.
    func showSharedConversationsCount(_ count: String?) {
        guard case .disclosure(let disclosure) = row, disclosure.command == .sharedConversations, let detail else {
            return
        }
        detail.stringValue = count ?? ""
        detail.isHidden = count == nil
        setAccessibilityLabel([disclosure.title, count, disclosure.subtitle].compactMap { $0 }.joined(separator: ", "))
        needsLayout = true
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
        case .notificationLevel, .choice, .link, .button:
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
        case .conversation, .link:
            return DetailsMetrics.conversationRow
        case .disclosure, .staticValue, .action, .button:
            return DetailsMetrics.row
        }
    }

    /// The space under a checkbox row's sentence.
    private static let checkboxFoot: CGFloat = 20
    /// The space between a select row's label and its box.
    private static let selectGap: CGFloat = 16
    /// A checkbox row's sentence width.
    private func checkboxTextWidth(in width: CGFloat) -> CGFloat {
        max(width - 2 * inset - DetailsCheckbox.headingTextInset - DetailsCheckbox.sentenceIndent, 40)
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
            placeTopicLinks()
        case .link:
            if let link {
                let size = link.intrinsicContentSize
                link.frame = CGRect(x: inset, y: ((height - size.height) / 2).rounded(), width: min(size.width, max(width - 2 * inset, 0)), height: size.height)
            }
        case .button:
            if let button {
                let size = button.intrinsicContentSize
                button.frame = CGRect(x: inset, y: ((height - size.height) / 2).rounded(), width: size.width, height: size.height)
            }
        case .toggle:
            let line = DetailsMetrics.rowLine
            let titleHeight = title.sizeThatFits(CGSize(width: width - 2 * inset, height: .greatestFiniteMagnitude)).height
            title.frame = CGRect(x: inset, y: (DetailsMetrics.labelRowPadding + (line - titleHeight) / 2).rounded(), width: width - 2 * inset, height: titleHeight)
            let textWidth = checkboxTextWidth(in: width)
            let top = DetailsMetrics.labelRowPadding + line
            if let detail {
                /// The square starts at the heading's text edge.
                let boxLeading = title.frame.minX + DetailsCheckbox.headingTextInset
                let lineHeight = detail.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                detail.frame = CGRect(x: boxLeading + DetailsCheckbox.sentenceIndent, y: top, width: textWidth, height: lineHeight)
                /// The first baseline in the row's top-down coordinates.
                let baseline = detail.alignmentRect(forFrame: detail.frame).minY + detail.firstBaselineOffsetFromTop
                /// The size of the square the checkbox draws.
                let side = DetailsCheckbox.side
                /// The centre of the raised capital letters in the sentence's first line.
                let centre = baseline - DetailsType.capCentreAboveBaseline(for: DetailsType.row)
                checkbox?.frame = CGRect(
                    x: boxLeading, y: centre - side / 2, width: side, height: side)
            }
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
            if let detail, !detail.isHidden {
                detail.sizeToFit()
                let detailWidth = min(detail.frame.width, max(right - leading - 80, 40))
                detail.frame = CGRect(x: right - detailWidth, y: ((height - detail.frame.height) / 2).rounded(), width: detailWidth, height: detail.frame.height)
                right = detail.frame.minX - 12
            }
            if let symbol, let image = symbol.image {
                let size = (symbol as? DetailsDisclosureMark)?.intrinsicContentSize ?? image.size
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
            value = NSAttributedString(string: label.value, attributes: [.font: DetailsType.row, .foregroundColor: valueInk])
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
            control.rects = rects.map { control.convert($0, from: self) }
            control.rowRects = rects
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = ContentButtonLook.fill(of: .plain, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
        CATransaction.commit()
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

    /// The focus ring: the row's rounded rect, inside the card's clip.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
    }

    /// The ring's bounds: the row less 3 pt on each side, so the card's rounded clip keeps all of it.
    override package var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 3, dy: 3)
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
        case .label, .toggle, .notificationLevel, .staticValue, .choice, .note, .link, .button: nil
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
        bubble.frame = CGRect(x: link.frame.minX - 8 - size.width, y: (link.frame.midY - size.height / 2).rounded(), width: size.width, height: size.height)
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

/// Schedules a details confirmation's departure after a duration on the window's clock; returns what cancels it.
package typealias DetailsDepartureSchedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> ToastDeparture

/// What a details card's hover is on: a pressable row, or the trailing link of a label row (Edit, Copy link), by index.
nonisolated package enum DetailsCardHover: Sendable, Hashable {
    /// A disclosure, action or conversation row.
    case row(Int)
    /// A label row's trailing link.
    case link(Int)
}

/// One web link of a topic (DESIGN 3.13.2's "links active", 3.22.2's links): a control laid over where the value draws
/// the link, taking clicks only on the link's own lines (2 pt round them), underlining it while hovered or pressed (the
/// row draws the underline), with the pointing hand, a stop of the key-view loop while Keyboard Navigation is on, its
/// focus ring on the link's lines, and the first click while Fabric's window is not the active one, as links take it. It
/// draws nothing itself; VoiceOver reads it as a link named by its words.
package final class DetailsTopicLink: KeyStopButton, PointerHoverable {
    /// The address it opens.
    package let address: String
    /// The link's lines, in the control's coordinates.
    package internal(set) var rects: [CGRect] = []
    /// The same lines in the row's coordinates, where a hit test's point arrives.
    package internal(set) var rowRects: [CGRect] = []
    /// Whether the pointer is over the link where a click reaches it.
    package private(set) var isHovered = false {
        didSet { lookChanged(isUnderlined) }
    }
    /// Whether the mouse is down on it.
    package private(set) var isPressed = false {
        didSet { lookChanged(isUnderlined) }
    }
    /// Hears whether the link is to be underlined.
    var lookChanged: (Bool) -> Void = { _ in }
    /// The hover.
    private let pointerHover = PointerHover(activity: .activeAlways)

    /// A link to `address`, drawn as `text`.
    init(address: String, text: String) {
        self.address = address
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        setVoiceOverRole(.link)
        setVoiceOverLabel(text)
        pointerHover.install(on: self)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Whether the row underlines the link: while hovered or pressed.
    package var isUnderlined: Bool {
        isHovered || isPressed
    }

    /// Shows or drops the underline as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        if hovered != isHovered {
            isHovered = hovered
        }
    }

    /// Only the link's own lines take a click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else {
            return nil
        }
        return rowRects.contains { $0.insetBy(dx: -2, dy: -2).contains(point) } ? self : nil
    }

    /// A link acts on the first click even while Fabric's window is not the active one.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// The mouse went down on the link: it shows pressed until the mouse comes up.
    override package func mouseDown(with event: NSEvent) {
        isPressed = true
    }

    /// The mouse came up: the link opens when it is still over it.
    override package func mouseUp(with event: NSEvent) {
        guard isPressed else {
            return
        }
        isPressed = false
        let point = convert(event.locationInWindow, from: nil)
        if rects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(point) }) {
            performClick(nil)
        }
    }

    /// The value draws the link; the control draws nothing.
    override package func draw(_ dirtyRect: NSRect) {}

    /// The focus ring follows the link's lines.
    override package func drawFocusRingMask() {
        for rect in rects {
            NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
        }
    }

    /// The ring's bounds: every line of the link.
    override package var focusRingMaskBounds: NSRect {
        rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) }
    }
}

/// "Link copied" beside a details link after it copied (Slack's confirmation beside Copy link, `channel-header/040`): 13 pt
/// Semibold in `bodyText` on an opaque `floatingPillOpaque` capsule with a 1 pt `hairline`, as C70's toast draws without
/// glass, taking no click and no focus.
package final class DetailsCopiedBubble: NSView {
    /// The words.
    package let text: String
    /// The words' view.
    private let label: NSTextField
    /// The edge.
    private let edge = InsideEdgeLayer()

    /// A bubble reading `text`.
    init(text: String) {
        self.text = text
        label = detailsLabel(text, font: FabricFont.font(size: 13, weight: .semibold, design: .standard))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(edge)
        addSubview(label)
        label.hideFromVoiceOver()
        setAccessibilityElement(false)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The words with 10 pt each side, 24 pt tall.
    override package var fittingSize: NSSize {
        label.sizeToFit()
        return NSSize(width: (label.frame.width + 20).rounded(.up), height: 24)
    }

    /// The bubble takes no click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The words centred, the capsule and its colours.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        label.sizeToFit()
        label.frame.origin = CGPoint(x: ((bounds.width - label.frame.width) / 2).rounded(), y: ((bounds.height - label.frame.height) / 2).rounded())
        label.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = FabricColor.resolved(.floatingPillOpaque, in: appearance).color.cgColor
        edge.place(in: bounds, radius: bounds.height / 2, width: 1, colour: FabricColor.resolved(.hairline, in: appearance).color.cgColor)
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
