package import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricStrings

/// Slack's drop highlight over a conversation card while files are dragged over it: the card dims under `modalScrim`, a
/// 2 pt dashed edge 8 pt inside the card (radius 12) marks the target, in `accent` where the drop is taken and in
/// `metaText` where it is refused, and a Liquid Glass card in the middle says where the files go ("Upload to
/// #design-review", "Files are added to your message, ready to send.") or why they can't go there. It never takes a
/// click: the drag passes through it to the card under it.
///
/// ```swift
/// highlight.show(.accepts(title: "Upload to #design-review"))
/// ```
package final class ConversationDropHighlight: NSView {
    /// What the highlight says.
    package enum Content: Equatable {
        /// The files become chips; the title names the conversation.
        case accepts(title: String)
        /// The drop is refused, with this title and explanation.
        case refused(title: String, detail: String)

        /// The highlight for `acceptance` over the conversation `subject`; `nil` where nothing is shown.
        init?(_ acceptance: ComposerDropAcceptance, subject: ComposerSubject) {
            switch acceptance {
            case .attaches:
                self = .accepts(title: Self.title(of: subject))
            case .refused(.cannotSend):
                self = .refused(title: L10n.composerDropRefusedTitle(), detail: L10n.composerDropRefusedDetail())
            case .refused(.needsFullAccount):
                self = .refused(title: L10n.composerDropRefusedTitle(), detail: GuestCopy.needsFullAccount(.sendAttachment))
            case .unavailable:
                return nil
            }
        }

        /// "Upload to #design-review" for a room anyone can join, "Upload to Ava Chen" otherwise.
        static func title(of subject: ComposerSubject) -> String {
            guard !subject.name.isEmpty else {
                return L10n.composerDropTitleUnnamed()
            }
            let name = subject.glyph == .number ? "#" + subject.name : subject.name
            return L10n.composerDropTitle(name: UserText(name))
        }

        /// The first line.
        package var title: String {
            switch self {
            case .accepts(let title), .refused(let title, _): title
            }
        }

        /// The second line.
        package var detail: String {
            switch self {
            case .accepts: L10n.composerDropDetail()
            case .refused(_, let detail): detail
            }
        }

        /// Whether the drop is taken.
        var accepts: Bool {
            if case .accepts = self { true } else { false }
        }
    }

    /// What the highlight shows.
    package private(set) var content = Content.accepts(title: "")
    /// The glass card in the middle.
    private let card = NSGlassEffectView()
    /// The card's symbol: files, or `nosign` for a refusal.
    private let symbol = NSImageView()
    /// The card's title.
    package let titleField = NSTextField(labelWithString: "")
    /// The card's second line.
    package let detailField = NSTextField(wrappingLabelWithString: "")
    /// The card's width at most.
    private static let cardWidth: CGFloat = 360
    /// The dashed edge's inset from the card's sides.
    private static let edgeInset: CGFloat = 8

    /// An empty highlight.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        card.cornerRadius = 16
        card.style = .regular
        let cardContent = NSView()
        symbol.imageScaling = .scaleProportionallyUpOrDown
        titleField.font = FabricFont.font(size: 17, weight: .bold, design: .standard)
        titleField.textColor = FabricColor.color(.glassLabel)
        titleField.alignment = .center
        titleField.lineBreakMode = .byTruncatingTail
        detailField.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        detailField.textColor = FabricColor.color(.glassSecondary)
        detailField.alignment = .center
        detailField.maximumNumberOfLines = 3
        for view in [symbol, titleField, detailField] as [NSView] {
            cardContent.addSubview(view)
            view.hideFromVoiceOver()
        }
        card.contentView = cardContent
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// A drag passes through to the card under the highlight; so does any click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Shows `content`.
    package func show(_ content: Content) {
        guard content != self.content || titleField.stringValue.isEmpty else {
            return
        }
        self.content = content
        titleField.stringValue = content.title
        detailField.stringValue = content.detail
        symbol.image = FabricSymbol.image(SymbolUse(content.accepts ? .docOnDoc : .nosign, 28))
        symbol.contentTintColor = FabricColor.color(content.accepts ? .accent : .metaText)
        setAccessibilityLabel(content.title)
        setAccessibilityValue(content.detail)
        needsLayout = true
        needsDisplay = true
    }

    /// Centres the card: the symbol, the title and the second line, 16 pt inside.
    override package func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(bounds.width - 48, 0))
        let inner = max(width - 32, 0)
        let detailHeight = detailField.attributedStringValue.boundingRect(
            with: CGSize(width: inner, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height.rounded(.up)
        let height = 20 + 32 + 10 + 22 + 4 + detailHeight + 20
        card.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
        // The glass's content view is not flipped: lay out from its top.
        symbol.frame = CGRect(x: (width - 32) / 2, y: height - 20 - 32, width: 32, height: 32)
        titleField.frame = CGRect(x: 16, y: height - 20 - 32 - 10 - 22, width: inner, height: 22)
        detailField.frame = CGRect(x: 16, y: 20, width: inner, height: detailHeight)
    }

    /// The scrim over the card and the dashed edge inside it.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.modalScrim).setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let edge = CGMutablePath()
        edge.addRoundedRect(in: bounds.insetBy(dx: Self.edgeInset, dy: Self.edgeInset), cornerWidth: 12, cornerHeight: 12)
        context.addPath(edge)
        context.setLineWidth(2)
        context.setLineDash(phase: 0, lengths: [6, 4])
        context.setStrokeColor(FabricColor.color(content.accepts ? .accent : .metaText).cgColor)
        context.strokePath()
    }
}
