package import AppKit
internal import SwiftUI

/// The bubble kinds the gallery draws (DESIGN.md C5 variants and fills).
nonisolated package enum GalleryBubble: String, CaseIterable, Sendable {
    /// An own bubble in an encrypted room: the blue gradient.
    case sent
    /// An own bubble in a room without end-to-end encryption: the green gradient.
    case plain
    /// Another's bubble.
    case received
    /// A reply quote's outline.
    case stroked
    /// A photo.
    case media
    /// A file card.
    case card
    /// An emoji-only message.
    case bare

    /// The sample text (a file card's name; a photo has none).
    package var text: String {
        switch self {
        case .sent, .plain: "See you at the crit."
        case .received: "Bring the extra rope for the second pitch, and the small cams too."
        case .stroked: "Which route?"
        case .media: ""
        case .card: "Route notes.pdf"
        case .bare: "🧗‍♀️🎉"
        }
    }

    /// The sides the variant appears on: the gradients are one's own, the grey fill another's, and the outline, photo,
    /// card and bare variants either.
    package var sides: [BubbleSide] {
        switch self {
        case .sent, .plain: [.sent]
        case .received: [.received]
        case .stroked, .media, .card, .bare: BubbleSide.allCases
        }
    }

    /// The gallery's name for the bubble on `side` at `position`: the side is named only for variants that take both.
    package func state(side: BubbleSide, position: RunPosition) -> String {
        sides.count > 1 ? "\(rawValue)-\(side)-\(position)" : "\(rawValue)-\(position)"
    }

    /// The style on `side` at `position`, `scale` and `appearance`; own bubbles take the gradient at the middle of a
    /// visible transcript.
    package func style(side: BubbleSide, position: RunPosition, scale: TranscriptScale, appearance: DesignAppearance) -> BubbleStyle {
        let middle: (OwnBubbleKind) -> BubbleStops = { kind in
            BubblePalette.stops(frameMinY: 340, frameMaxY: 372, visibleTop: 0, visibleHeight: 720, kind: kind, appearance: appearance)
        }
        let variant: BubbleVariant
        switch self {
        case .sent: variant = .own(.sent, middle(.sent))
        case .plain: variant = .own(.plain, middle(.plain))
        case .received: variant = .received
        case .stroked: variant = .stroked
        case .media: variant = .media
        case .card: variant = .card
        case .bare: variant = .bare
        }
        return BubbleStyle(side: side, tail: self == .bare ? .none : position.tail, variant: variant, scale: scale)
    }
}

/// Where in the visible transcript the gallery's gradient samples sit.
nonisolated package enum GradientSample: String, CaseIterable, Sendable {
    /// At the top.
    case top
    /// In the middle.
    case middle
    /// At the composer.
    case bottom

    /// The sample's position as a share of the visible height.
    package var fraction: CGFloat {
        switch self {
        case .top: 0
        case .middle: 0.5
        case .bottom: 1
        }
    }
}

/// The content cards the gallery shows, one per use of C20, each in the words, symbol and buttons its section of
/// DESIGN.md gives it, so the packages that draw these cards can copy them.
nonisolated package enum GalleryCard: String, CaseIterable, Sendable {
    /// The tier-3 health card.
    case health
    /// The identity-change notice (3.14).
    case identityChange = "identity-change"
    /// An incoming verification request from another person (3.14).
    case verificationRequest = "verification-request"
    /// A server notice of a reached usage limit (3.20).
    case serverNotice = "server-notice"

    /// The card's content.
    @MainActor
    package var content: ContentCardContent {
        switch self {
        case .health:
            ContentCardContent(
                symbol: .warning, title: "Fabric can't reach example.org", body: "Messages you send wait until the server answers.",
                buttons: [CardButton(title: "Details", role: .secondary) {}, CardButton(title: "Try Again", role: .primary) {}])
        case .identityChange:
            ContentCardContent(
                symbol: .warning, title: "Alice's identity changed",
                body: "This can happen when Alice resets their account or signs in on a new device. Verify Alice again to be sure.",
                buttons: [CardButton(title: "Not Now", role: .secondary) {}, CardButton(title: "Verify Alice…", role: .primary) {}])
        case .verificationRequest:
            ContentCardContent(
                symbol: .verificationRequest, title: "Alice wants to verify.", body: nil,
                buttons: [CardButton(title: "Ignore", role: .secondary) {}, CardButton(title: "Verify…", role: .primary) {}])
        case .serverNotice:
            ContentCardContent(
                symbol: .warning, title: "Message from example.org",
                body: "example.org has reached its limit of monthly users. New connections are refused until an administrator raises it.",
                buttons: [CardButton(title: "Show Notice", role: .primary) {}])
        }
    }
}

/// A sample form for the C18 renders, written as each layout's forms are: in columns, labels end in colons, a section
/// break is a separator across the pane and the explanation is secondary text under its control; in a grouped sheet,
/// labels have no colons and the explanation is the section's footer.
struct GallerySampleForm: View {
    /// The layout the form is written for.
    let layout: FormLayout

    /// The form.
    var body: some View {
        Form {
            Toggle("Show message previews", isOn: .constant(true))
            Picker(label("Keep messages"), selection: .constant(0)) {
                Text("Forever").tag(0)
                Text("One Year").tag(1)
            }
            switch layout {
            case .settingsColumns:
                FormSectionBreak()
                Section {
                    LabeledContent(label("Server"), value: "example.org")
                    Button("Export Logs…") {}
                    FormExplanation("Logs never include message text.")
                }
            case .groupedSheet:
                Section {
                    LabeledContent(label("Server"), value: "example.org")
                    Button("Export Logs…") {}
                } footer: {
                    Text("Logs never include message text.")
                }
            }
        }
        .padding(16)
    }

    /// A row's label: ending in a colon in columns, bare in a grouped sheet.
    private func label(_ words: String) -> String {
        switch layout {
        case .settingsColumns: words + ":"
        case .groupedSheet: words
        }
    }
}

/// Whether a gallery bubble shows the keyboard focus ring.
nonisolated package enum GalleryFocus: Sendable, Hashable {
    /// No focus.
    case unfocused
    /// The bubble has keyboard focus: the system focus ring around its path (C5 Selection).
    case focused
}

/// One bubble with its content, laid out as the transcript does: the text measured at the widest it may be, the body
/// the widest laid-out line plus the insets, the tail below the body.
package final class GalleryBubbleView: NSView {
    /// The bubble's layers.
    package let bubble = BubbleLayer()
    /// The bubble's text; a photo has none.
    package let label: NSTextField?
    /// A file card's sample content: its document picture and its kind and size.
    private let card: GalleryCardContent?
    /// The style drawn.
    package let style: BubbleStyle
    /// Whether the focus ring shows.
    package let focus: GalleryFocus
    /// The display options the bubble follows.
    private let options: DisplayOptions
    /// The body's size, from the measured text.
    package let bodySize: CGSize

    /// The width of the transcript the gallery's bubbles stand in, at the default scale.
    package static let transcriptWidth: CGFloat = 400
    /// The room left for the focus ring around the bubble.
    private static let ringRoom: CGFloat = 4

    /// A bubble of `style` holding `text`, with the focus ring when `focus` says so.
    package init(bubble style: BubbleStyle, text: String, options: DisplayOptions, focus: GalleryFocus = .unfocused) {
        self.style = style
        self.options = options
        self.focus = focus
        let font = FabricFont.font(style.variant == .bare ? .bubbleEmojiOnly : .bubbleBody, scale: style.scale)
        let transcript = Self.transcriptWidth * style.scale.factor
        let limit = BubbleGeometry.textWidthLimit(transcriptWidth: transcript, scale: style.scale)
        switch style.variant {
        case .media:
            label = nil
            card = nil
            let width = FabricMetric.mediaBubbleWidth(maxBubbleWidth: FabricMetric.maxBubbleWidth(transcriptWidth: transcript), scale: style.scale)
            bodySize = CGSize(width: width, height: (width * 0.7).rounded())
        case .card:
            let content = GalleryCardContent(name: text, scale: style.scale)
            label = nil
            card = content
            bodySize = BubbleGeometry.bodySize(text: content.size, transcriptWidth: transcript, scale: style.scale)
        case .bare:
            let field = Self.field(text, font: font, limit: limit)
            label = field
            card = nil
            bodySize = Self.measure(text, font: font, limit: limit)
        case .own, .received, .stroked:
            let field = Self.field(text, font: font, limit: limit)
            label = field
            card = nil
            bodySize = BubbleGeometry.bodySize(text: Self.measure(text, font: font, limit: limit), transcriptWidth: transcript, scale: style.scale)
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(bubble)
        if let label {
            addSubview(label)
        }
        if let card {
            addSubview(card)
        }
        frame = CGRect(origin: .zero, size: CGSize(width: transcript + 2 * Self.ringRoom, height: bodySize.height + tailRoom + 2 * Self.ringRoom))
    }

    /// Gallery bubbles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The bubble lays out in flipped coordinates, as the transcript does.
    override package var isFlipped: Bool {
        true
    }

    /// The room the tail hangs into below the body.
    private var tailRoom: CGFloat {
        FabricMetric[.tailDrop, scale: style.scale] + 1
    }

    /// The text's laid-out size at `limit`: its widest line without the spaces a wrapped line ends in, and its lines'
    /// height, rounded up to whole points, which is what a bubble is sized from (C5 Size). The space where a line wraps
    /// takes no room on screen, so counting it would leave the trailing padding wider than the leading one.
    package static func measure(_ text: String, font: NSFont, limit: CGFloat) -> CGSize {
        let string = NSAttributedString(string: text, attributes: [.font: font])
        let used = string.boundingRect(with: CGSize(width: limit, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let area = CGMutablePath()
        area.addRect(CGRect(x: 0, y: 0, width: limit, height: 1_000_000))
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), area, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        let widest = lines.map { CTLineGetBoundsWithOptions($0, []).width - CTLineGetTrailingWhitespaceWidth($0) }.max() ?? 0
        return CGSize(width: widest.rounded(.up), height: used.height.rounded(.up))
    }

    /// A wrapping label of `text` in `font`, laid out at most `limit` wide.
    private static func field(_ text: String, font: NSFont, limit: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = font
        field.maximumNumberOfLines = 0
        field.lineBreakMode = .byWordWrapping
        field.preferredMaxLayoutWidth = limit
        field.isSelectable = false
        return field
    }

    /// The body's frame in the view.
    package var bodyFrame: CGRect {
        let size = bodySize
        let room = Self.ringRoom
        let leading = style.side == .sent ? bounds.width - room - size.width : room
        let x = style.direction == .rightToLeft ? bounds.width - leading - size.width : leading
        return CGRect(x: x, y: room, width: size.width, height: size.height)
    }

    /// Places the body at its side and applies the style.
    override package func layout() {
        super.layout()
        let body = bodyFrame
        bubble.frame = body
        bubble.isHidden = style.variant == .bare
        let appearance = DesignAppearance(effectiveAppearance, contrast: options.contrast)
        bubble.apply(style, appearance: appearance, options: options)
        // A waiting bubble fades as a whole, text included (2.6 `bubblePending`): one group opacity on this view.
        layer?.allowsGroupOpacity = true
        alphaValue = style.groupOpacity(in: appearance)
        if style.variant == .media {
            bubble.setMediaImage(GallerySamplePicture.image)
        }
        let insets = CGSize(width: FabricMetric[.bubbleInsetH, scale: style.scale], height: FabricMetric[.bubbleInsetV, scale: style.scale])
        let content = style.variant == .bare ? body : body.insetBy(dx: insets.width, dy: insets.height)
        label?.frame = TextFieldPadding.frame(around: content)
        label?.textColor = FabricColor.color(textRole)
        card?.frame = content
    }

    /// Re-applies the style in a new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The focus ring follows the bubble's path, tail included (C5 Selection).
    override package var focusRingMaskBounds: NSRect {
        BubbleFocusRing.maskBounds(body: bodyFrame, style: style)
    }

    /// Draws the bubble's path as the focus ring's mask.
    override package func drawFocusRingMask() {
        BubbleFocusRing.drawMask(body: bodyFrame, style: style)
    }

    /// An offscreen window is never key, so the system never draws the ring there: a focused gallery bubble draws it
    /// itself, through the same mask, in the system's focus ring style (DESIGN.md 5.4).
    override package func draw(_ dirtyRect: NSRect) {
        guard focus == .focused else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSFocusRingPlacement.only.set()
        drawFocusRingMask()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The text's colour role.
    private var textRole: ColourRole {
        switch style.variant {
        case .own: .bubbleTextSent
        case .stroked: style.side == .sent ? .replyQuoteTextOwn : .replyQuoteTextOther
        case .received, .card, .media, .bare: .bubbleTextReceived
        }
    }
}

/// A file card's sample content in the gallery (the card's real content is C6, W14.5) at the measured size [M 29b,
/// M63]: a `fileCardThumbnail` (59 pt) square document picture at the bubble's 12 pt inset, the file's name in
/// `cardTitle` and its kind and size in `cardSubtitle` secondary text beside it, and the content as tall as a
/// `fileCardHeight` (89 pt) card less the bubble's vertical insets, so the card variant's corners and tail show on a
/// real card's body.
private final class GalleryCardContent: NSView {
    /// The file's name.
    private let name: NSTextField
    /// The file's kind and size.
    private let detail: NSTextField
    /// The document picture.
    private let picture: GalleryDocumentPicture
    /// The content's size.
    let size: CGSize

    /// The space between the picture and the words.
    private static let gap: CGFloat = 10

    /// Content naming `name` at `scale`.
    init(name text: String, scale: TranscriptScale) {
        name = NSTextField(labelWithString: text)
        detail = NSTextField(labelWithString: "PDF Document · 2.4 MB")
        let s = scale.factor
        let thumbnail = FabricMetric[.fileCardThumbnail] * s
        picture = GalleryDocumentPicture(frame: CGRect(x: 0, y: 0, width: thumbnail, height: thumbnail))
        name.font = FabricFont.font(.cardTitle, scale: scale)
        detail.font = FabricFont.font(.cardSubtitle, scale: scale)
        name.textColor = FabricColor.color(.bubbleTextReceived)
        detail.textColor = FabricColor.color(.secondaryLabel)
        let words = CGSize(
            width: (max(name.fittingSize.width, detail.fittingSize.width) - 2 * TextFieldPadding.horizontal).rounded(.up),
            height: name.fittingSize.height + detail.fittingSize.height)
        let height = (FabricMetric[.fileCardHeight] - 2 * FabricMetric[.bubbleInsetV]) * s
        size = CGSize(width: picture.frame.width + Self.gap * s + words.width, height: max(height, picture.frame.height, words.height))
        super.init(frame: CGRect(origin: .zero, size: size))
        addSubview(picture)
        addSubview(name)
        addSubview(detail)
    }

    /// Card contents are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays out top to bottom.
    override var isFlipped: Bool {
        true
    }

    /// The picture leading, the name over the detail beside it, centred as a block; the fields reach their padding past
    /// the words, so the words start `gap` after the picture and end at the content's edge.
    override func layout() {
        super.layout()
        let s = picture.frame.width / FabricMetric[.fileCardThumbnail]
        picture.setFrameOrigin(CGPoint(x: 0, y: ((bounds.height - picture.frame.height) / 2).rounded()))
        let x = picture.frame.maxX + Self.gap * s
        let nameSize = name.fittingSize, detailSize = detail.fittingSize
        let top = ((bounds.height - nameSize.height - detailSize.height) / 2).rounded()
        name.frame = TextFieldPadding.frame(around: CGRect(x: x, y: top, width: bounds.width - x, height: nameSize.height))
        detail.frame = TextFieldPadding.frame(around: CGRect(x: x, y: top + nameSize.height, width: bounds.width - x, height: detailSize.height))
    }
}

/// The leading part of a conversation row for the unread marks' gallery cells (DESIGN.md C3): the row's leading edge
/// drawn as a `separator` line, the selection from `rowSelectionInset` when the row is selected (flat `systemBlue`, as
/// the selection material renders offscreen, 5.4), the mark placed by `UnreadMarkView.frame(rowHeight:rowWidth:
/// layoutDirection:)` and the row's avatar at `rowAvatarLeading`, so the mark's centre can be read against all three.
package final class UnreadRowSampleView: NSView {
    /// The mark, placed as a row places it.
    package let markView: UnreadMarkView
    /// The row's avatar.
    private let avatar = AvatarView(size: .size40)
    /// Whether the row is selected.
    private let emphasis: MarkEmphasis

    /// How much of the row the sample shows past the avatar.
    private static let trailingRoom: CGFloat = 12

    /// The leading part of a row showing `mark` with `emphasis`.
    package init(mark: UnreadMark, emphasis: MarkEmphasis) {
        self.emphasis = emphasis
        markView = UnreadMarkView(mark: mark)
        markView.emphasis = emphasis
        let height = FabricMetric[.rowHeight]
        let width = FabricMetric[.rowAvatarLeading] + FabricMetric[.rowAvatar] + Self.trailingRoom
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height))
        markView.frame = UnreadMarkView.frame(rowHeight: height, rowWidth: width, layoutDirection: .leftToRight)
        avatar.setFrameOrigin(CGPoint(x: FabricMetric[.rowAvatarLeading], y: (height - FabricMetric[.rowAvatar]) / 2))
        avatar.show(.monogram(.initials("AC"), .person))
        addSubview(avatar)
        addSubview(markView)
    }

    /// Samples are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Draws the row's leading edge and, when selected, the selection.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        if emphasis == .selected {
            FabricColor.resolved(.appKit(.systemBlue), in: appearance).color.setFill()
            CGRect(x: FabricMetric[.rowSelectionInset], y: 0, width: bounds.width - FabricMetric[.rowSelectionInset], height: bounds.height).fill()
        }
        FabricColor.resolved(.separator, in: appearance).color.setFill()
        CGRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// A plain document page drawn in code for the sample card: a white sheet with a folded corner and a few grey lines.
private final class GalleryDocumentPicture: NSView {
    /// Draws the page.
    override func draw(_ dirtyRect: NSRect) {
        let s = bounds.width / 30
        let page = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3 * s, yRadius: 3 * s)
        SRGBValue(hex: 0xFAFAFA).color.setFill()
        page.fill()
        SRGBValue(hex: 0xBDBDBD).color.setFill()
        for row in 0..<5 {
            CGRect(x: 5 * s, y: bounds.height - (9 + CGFloat(row) * 5) * s, width: (row == 4 ? 12 : 20) * s, height: 1.5 * s).fill()
        }
    }
}

/// A column of own bubbles down a visible transcript, showing the sent gradient's change from top to bottom (2.7).
package final class GradientColumnView: NSView {
    /// The bubbles, top first.
    package let bubbles: [BubbleLayer]

    /// The column's height, standing for the visible transcript.
    package static let visibleHeight: CGFloat = 360
    /// How many bubbles the column holds.
    package static let count = 8

    /// A column of `kind` bubbles in `appearance`.
    package init(kind: OwnBubbleKind, appearance: DesignAppearance, options: DisplayOptions) {
        bubbles = (0..<Self.count).map { _ in BubbleLayer() }
        super.init(frame: CGRect(x: 0, y: 0, width: 140, height: Self.visibleHeight))
        wantsLayer = true
        let pitch = Self.visibleHeight / CGFloat(Self.count)
        for (index, bubble) in bubbles.enumerated() {
            layer?.addSublayer(bubble)
            let top = CGFloat(index) * pitch + 4
            bubble.frame = CGRect(x: 40, y: top, width: 96, height: 32)
            let stops = BubblePalette.stops(
                frameMinY: top, frameMaxY: top + 32, visibleTop: 0, visibleHeight: Self.visibleHeight, kind: kind, appearance: appearance)
            bubble.apply(BubbleStyle(side: .sent, tail: .curled, variant: .own(kind, stops)), appearance: appearance, options: options)
        }
    }

    /// Columns are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The column runs top to bottom, as the transcript does.
    override package var isFlipped: Bool {
        true
    }
}

/// A tapback glyph on a square tile of the badge's fill, grey for another's reaction and blue for one's own, to show the
/// glyphs of 2.8 in the colours they sit on. The tile is a stand-in that does not look like a badge: `tapbackBadge`'s
/// circle with its two-circle thought tail is C9's, built by W14.6, and a plain circle here would read as that badge.
package final class TapbackGlyphSample: NSView {
    /// The glyph.
    package let glyph: ClassicTapback
    /// Whose reaction it is.
    package let ownership: TapbackOwnership
    /// The appearance the tile and glyph resolve in (high contrast included, which no offscreen appearance carries).
    private let badgeAppearance: DesignAppearance

    /// A tile showing `glyph`.
    package init(glyph: ClassicTapback, ownership: TapbackOwnership, appearance: DesignAppearance) {
        self.glyph = glyph
        self.ownership = ownership
        badgeAppearance = appearance
        let side = FabricMetric[.tapbackBadge]
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
    }

    /// Tiles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The stand-in tile's corner radius: small, so the tile reads as a swatch and not as a badge.
    package static let tileRadius: CGFloat = 4

    /// Draws the tile and the glyph.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let appearance = badgeAppearance
        FabricColor.resolved(ownership == .own ? .tapbackOwn : .tapbackOther, in: appearance).color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.tileRadius, yRadius: Self.tileRadius).fill()
        let side = TapbackGlyphRenderer.glyphSide
        let rect = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        TapbackGlyphRenderer.draw(glyph, ownership: ownership, appearance: appearance, in: rect, context: context)
    }
}

/// A swatch of one colour role over the window background, half over a checker so alpha shows.
package final class ColourSwatchView: NSView, GalleryDrawnColours {
    /// The role shown.
    package let role: ColourRole
    /// The appearance it resolves in.
    private let swatchAppearance: DesignAppearance

    /// A swatch of `role` in `appearance`.
    package init(role: ColourRole, appearance: DesignAppearance) {
        self.role = role
        swatchAppearance = appearance
        super.init(frame: CGRect(x: 0, y: 0, width: 56, height: 28))
    }

    /// Swatches are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The checks behind the swatch in `separator`, the role over them and the `separator` outline.
    package var drawnColours: [GalleryDrawnColour] {
        [GalleryDrawnColour(property: .fill, role: .separator), GalleryDrawnColour(property: .fill, role: role), GalleryDrawnColour(property: .stroke, role: .separator)]
    }

    /// Draws the swatch.
    override package func draw(_ dirtyRect: NSRect) {
        let half = CGRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)
        FabricColor.resolved(.separator, in: swatchAppearance).color.setFill()
        for row in 0..<4 {
            for column in 0..<4 where (row &+ column) % 2 == 0 {
                CGRect(x: half.minX + CGFloat(column) * 7, y: CGFloat(row) * 7, width: 7, height: 7).fill()
            }
        }
        FabricColor.resolved(role, in: swatchAppearance).color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).fill()
        FabricColor.resolved(.separator, in: swatchAppearance).color.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
    }
}

/// A sample picture for media bubbles, drawn in code.
@MainActor
private enum GallerySamplePicture {
    /// The picture.
    static let image = NSImage(size: CGSize(width: 160, height: 120), flipped: false, drawingHandler: draw)

    /// Draws the picture: a warm sky over a violet ridge.
    nonisolated private static func draw(_ rect: NSRect) -> Bool {
        NSGradient(starting: SRGBValue(hex: 0xF6D365).color, ending: SRGBValue(hex: 0xFDA085).color)?.draw(in: rect, angle: -90)
        SRGBValue(hex: 0x5B4B8A).color.setFill()
        let ridge = NSBezierPath()
        ridge.move(to: CGPoint(x: 0, y: 0))
        ridge.line(to: CGPoint(x: 60, y: 75))
        ridge.line(to: CGPoint(x: 100, y: 40))
        ridge.line(to: CGPoint(x: 160, y: 85))
        ridge.line(to: CGPoint(x: 160, y: 0))
        ridge.close()
        ridge.fill()
        return true
    }
}
