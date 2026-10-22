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

    /// The sample text.
    package var text: String {
        switch self {
        case .sent, .plain: "See you at the crit."
        case .received: "Bring the extra rope for the second pitch"
        case .stroked: "Which route?"
        case .media: ""
        case .card: "Route notes.pdf"
        case .bare: "🧗‍♀️🎉"
        }
    }

    /// The bubble's side.
    package var side: BubbleSide {
        switch self {
        case .sent, .plain, .media, .bare: .sent
        case .received, .stroked, .card: .received
        }
    }

    /// The style at `position`, `scale` and `appearance`; own bubbles take the gradient at the middle of a visible
    /// transcript.
    package func style(position: RunPosition, scale: TranscriptScale, appearance: DesignAppearance) -> BubbleStyle {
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

/// The content cards the gallery shows, one per use of C20.
nonisolated package enum GalleryCard: String, CaseIterable, Sendable {
    /// The tier-3 health card.
    case health
    /// The identity-change notice.
    case identityChange = "identity-change"
    /// An incoming verification request.
    case verificationRequest = "verification-request"
    /// A server notice.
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
                symbol: .authenticityWarning, title: "Priya's identity changed", body: "Confirm it's still Priya before you send.",
                buttons: [CardButton(title: "Confirm", role: .primary) {}])
        case .verificationRequest:
            ContentCardContent(
                symbol: .verified, title: "Alice wants to verify", body: "Compare emoji on both devices.",
                buttons: [CardButton(title: "Ignore", role: .secondary) {}, CardButton(title: "Verify", role: .primary) {}])
        case .serverNotice:
            ContentCardContent(symbol: .verified, title: "Server notice", body: "Maintenance tonight from 22:00 for an hour.", buttons: [])
        }
    }
}

/// A sample settings form for the C18 renders.
struct GallerySampleForm: View {
    /// The form.
    var body: some View {
        Form {
            Toggle("Show message previews", isOn: .constant(true))
            Picker("Keep messages:", selection: .constant(0)) {
                Text("Forever").tag(0)
                Text("One Year").tag(1)
            }
            Section {
                LabeledContent("Server:", value: "example.org")
                Button("Export Logs…") {}
            } footer: {
                Text("Logs never include message text.")
            }
        }
        .padding(16)
    }
}

/// One bubble with its text, laid out as the transcript does: text plus insets, the tail below the body.
package final class GalleryBubbleView: NSView {
    /// The bubble's layers.
    package let bubble = BubbleLayer()
    /// The bubble's text.
    package let label: NSTextField
    /// The style drawn.
    package let style: BubbleStyle
    /// The display options the bubble follows.
    private let options: DisplayOptions

    /// The width of the cell the bubble sits in.
    package static let cellWidth: CGFloat = 300

    /// A bubble of `style` holding `text`.
    package init(bubble style: BubbleStyle, text: String, options: DisplayOptions) {
        self.style = style
        self.options = options
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(bubble)
        label.font = FabricFont.font(style.variant == .bare ? .bubbleEmojiOnly : .bubbleBody, scale: style.scale)
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.preferredMaxLayoutWidth = maximumTextWidth
        addSubview(label)
        frame = CGRect(origin: .zero, size: CGSize(width: Self.cellWidth * style.scale.factor, height: bodySize.height + tailRoom + 4))
    }

    /// Gallery bubbles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The bubble lays out in flipped coordinates, as the transcript does.
    override package var isFlipped: Bool {
        true
    }

    /// The widest the text may be.
    private var maximumTextWidth: CGFloat {
        Self.cellWidth * style.scale.factor * 0.85 - 2 * FabricMetric[.bubbleInsetH, scale: style.scale]
    }

    /// The room the tail hangs into below the body.
    private var tailRoom: CGFloat {
        FabricMetric[.tailDrop, scale: style.scale] + 1
    }

    /// The body's size: the text plus insets (a photo's own size; no bubble for emoji), at least as wide as tall.
    package var bodySize: CGSize {
        let s = style.scale.factor
        switch style.variant {
        case .media:
            return CGSize(width: 160 * s, height: 120 * s)
        case .bare:
            return label.fittingSize
        default:
            let text = label.fittingSize
            let height = text.height + 2 * FabricMetric[.bubbleInsetV, scale: style.scale]
            return CGSize(width: max(height, text.width + 2 * FabricMetric[.bubbleInsetH, scale: style.scale]), height: height)
        }
    }

    /// Places the body at its side and applies the style.
    override package func layout() {
        super.layout()
        let size = bodySize
        let leading = style.side == .sent ? bounds.width - size.width - 2 : 2
        let x = style.direction == .rightToLeft ? bounds.width - leading - size.width : leading
        let body = CGRect(x: x, y: 2, width: size.width, height: size.height)
        bubble.frame = body
        bubble.isHidden = style.variant == .bare
        bubble.apply(style, appearance: DesignAppearance(effectiveAppearance, contrast: options.contrast), options: options)
        if style.variant == .media {
            bubble.setMediaImage(GallerySamplePicture.image)
        }
        let text = label.fittingSize
        label.frame = style.variant == .bare
            ? body
            : CGRect(
                x: body.minX + FabricMetric[.bubbleInsetH, scale: style.scale], y: body.minY + FabricMetric[.bubbleInsetV, scale: style.scale],
                width: text.width, height: text.height)
        label.textColor = FabricColor.color(textRole)
    }

    /// Re-applies the style in a new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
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

/// A tapback glyph on a 28 pt badge: grey for another's reaction, blue for one's own.
package final class TapbackBadgeSample: NSView {
    /// The glyph.
    package let glyph: ClassicTapback
    /// Whose reaction it is.
    package let ownership: TapbackOwnership
    /// The appearance the badge resolves in (high contrast included, which no offscreen appearance carries).
    private let badgeAppearance: DesignAppearance

    /// A badge of `glyph`.
    package init(glyph: ClassicTapback, ownership: TapbackOwnership, appearance: DesignAppearance) {
        self.glyph = glyph
        self.ownership = ownership
        badgeAppearance = appearance
        let side = FabricMetric[.tapbackBadge]
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
    }

    /// Badges are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Draws the badge and the glyph.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let appearance = badgeAppearance
        FabricColor.resolved(ownership == .own ? .tapbackOwn : .tapbackOther, in: appearance).color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let side = TapbackGlyphRenderer.glyphSide
        let rect = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        TapbackGlyphRenderer.draw(glyph, ownership: ownership, appearance: appearance, in: rect, context: context)
    }
}

/// A swatch of one colour role over the window background, half over a checker so alpha shows.
package final class ColourSwatchView: NSView {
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
