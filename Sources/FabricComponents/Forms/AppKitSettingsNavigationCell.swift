package import AppKit

/// The visual content of a Settings navigation row. The table supplies its selection and owns accessibility and actions.
package final class AppKitSettingsNavigationCell: NSView {
    /// How the table's choice is painted in the current window.
    nonisolated package enum Selection: Equatable {
        /// No committed selection on this row.
        case none
        /// The selected row in a key window.
        case key
        /// The selected row in an inactive window.
        case notKey
    }

    /// Roles for a label, account name, trailing detail, or symbol.
    nonisolated package enum Role {
        /// A pane or command title.
        case title
        /// The signed-in account's display name.
        case account
        /// An identifying detail or an informational line.
        case detail
        /// A monochrome pane or command symbol.
        case symbol
    }

    /// The content inputs for the five rows of Settings navigation.
    package enum Content {
        /// A category with a symbol and an optional trailing count badge.
        case pane(String, symbol: NSImage?, badge: NSView?)
        /// The account's title, presentation of its ID, and already prepared picture.
        case account(String, detail: String?, titleBreak: NSLineBreakMode, detailBreak: NSLineBreakMode, picture: NSView)
        /// Add Account, with its symbol on a neutral tile.
        case command(String, symbol: NSImage?)
        /// A two-line explanation while accounts cannot be read.
        case note(String)
        /// A longer status with a native action below it.
        case notice(String, button: NSButton)
    }

    /// The rail's account image and command tile share one size.
    nonisolated package static let pictureSide: CGFloat = 20
    /// The pane SF Symbol point size.
    nonisolated package static let symbolSize: CGFloat = 13
    /// The plus SF Symbol point size.
    nonisolated package static let commandSymbolSize: CGFloat = 11
    /// The symbol column center relative to the selection's leading edge.
    private static let glyphCentre: CGFloat = 16.5
    /// The leading text inset relative to the selection's leading edge.
    private static let textInset: CGFloat = 32
    /// The leading text inset of a pane row drawn without its symbol.
    private static let bareTextInset: CGFloat = 9
    /// The first line's baseline measured from the top.
    private static let baseline: CGFloat = 21.75
    /// The gutter between the account name and ID and between the title and count badge.
    private static let detailGap: CGFloat = 6
    /// The minimum share of the line the ID keeps if the account name is long.
    private static let detailMinimum: CGFloat = 56
    /// The right inset for labels and badges.
    private static let trailingInset: CGFloat = 8
    /// The leading and trailing text padding built into a native label field.
    private static let fieldPadding: CGFloat = 2
    /// The pane symbol's cell is slightly larger than the symbol.
    private static let symbolPadding: CGFloat = 4
    /// The notice's top and inter-line action spacing.
    private static let noticeGap: CGFloat = 4
    /// The native action inset that lines up its title with the first line.
    private static let actionInset: CGFloat = 6

    /// The state drives text, symbol and count badge ink together.
    package var selection: Selection = .none {
        didSet {
            if selection != oldValue { needsLayout = true }
        }
    }
    /// Whether a pane row leaves out its symbol and starts its label near the plate's edge, as Slack's tabs do in a narrow window.
    package var hidesPaneSymbol = false {
        didSet {
            if hidesPaneSymbol != oldValue { needsLayout = true }
        }
    }

    /// The row's fixed content and already composed badge, picture, or action when applicable.
    private let content: Content
    /// The Settings theme resolves fonts and inks for each role in this state.
    private let attributes: (Role, Selection, NSAppearance) -> [NSAttributedString.Key: Any]
    /// The neutral fill of the command's backing tile.
    private let tileColour: (NSAppearance) -> NSColor
    /// Refreshes the injected count badge when row selection changes.
    private let updateBadge: (Selection) -> Void
    /// The primary line, including wrapping in note and notice rows.
    private let title = NSTextField(labelWithString: "")
    /// The identifying text in account rows.
    private let detail = NSTextField(labelWithString: "")
    /// The symbol's palette is fixed before AppKit applies the table's emphasis.
    private let glyph = SettingsNavigationGlyph(frame: .zero)
    /// The command's rounded background.
    private let tile = NSBox()

    /// Builds one of the navigation row contents, using its table's theme and optional accessory.
    package init(
        _ content: Content,
        attributes: @escaping (Role, Selection, NSAppearance) -> [NSAttributedString.Key: Any],
        tileColour: @escaping (NSAppearance) -> NSColor,
        updateBadge: @escaping (Selection) -> Void = { _ in }
    ) {
        self.content = content
        self.attributes = attributes
        self.tileColour = tileColour
        self.updateBadge = updateBadge
        super.init(frame: .zero)
        setAccessibilityElement(false)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        addDecoration(title)
        switch content {
        case .pane(_, _, let badge):
            addDecoration(glyph)
            if let badge { addDecoration(badge) }
        case .account(_, let text, let titleBreak, let detailBreak, let picture):
            title.lineBreakMode = titleBreak
            detail.lineBreakMode = detailBreak
            detail.maximumNumberOfLines = 1
            if text != nil { addDecoration(detail) }
            addDecoration(picture)
        case .command:
            tile.boxType = .custom
            tile.borderWidth = 0
            tile.cornerRadius = PersonPictureTokens.radius(side: Self.pictureSide)
            tile.contentViewMargins = .zero
            tile.titlePosition = .noTitle
            addDecoration(tile)
            addDecoration(glyph)
        case .note:
            configureWrapping(lines: 2)
        case .notice(_, let button):
            configureWrapping(lines: 8)
            button.setAccessibilityElement(false)
            addSubview(button)
        }
        glyph.imageScaling = .scaleNone
        glyph.drawsFlat = true
    }

    /// Navigation cells are built in code.
    package required init?(coder: NSCoder) { nil }

    /// The baseline and glyph position are measured from the top.
    override package var isFlipped: Bool { true }

    /// The row uses the same inks as the rest of the opaque Settings surface.
    override package var allowsVibrancy: Bool { false }

    /// Installs a decorative view. The table exposes the row separately as one element.
    private func addDecoration(_ view: NSView) {
        view.setAccessibilityElement(false)
        (view as? NSControl)?.cell?.setAccessibilityElement(false)
        addSubview(view)
    }

    /// A note or notice can wrap inside the same column as the labels.
    private func configureWrapping(lines: Int) {
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = lines
        title.cell?.wraps = true
        title.cell?.usesSingleLineMode = false
    }

    /// The labels start inside the leading edge of the row plate.
    private var textLeading: CGFloat { SettingsRowPlate.Variant.navigationInset + Self.textInset }

    /// The common trailing edge of the text and badge column.
    private var textTrailing: CGFloat { max(textLeading, bounds.width - Self.trailingInset) }

    /// Fits a square inside the leading picture column.
    private func leadingFrame(side: CGFloat) -> CGRect {
        let x = SettingsRowPlate.Variant.navigationInset + Self.glyphCentre - side / 2
        let y = (SettingsRowPlate.Variant.navigationHeight - side) / 2
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Re-resolves the section's palette on an appearance change.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Measures each label at the navigation baseline and reserves room for the accessories.
    override package func layout() {
        super.layout()
        switch content {
        case .pane(let text, let symbol, let badge):
            show(hidesPaneSymbol ? nil : symbol, in: leadingFrame(side: Self.symbolSize + Self.symbolPadding), selection: selection)
            var trailing = textTrailing
            if let badge {
                updateBadge(selection)
                let size = badge.fittingSize
                badge.frame = CGRect(x: trailing - size.width, y: (bounds.height - size.height) / 2,
                                     width: size.width, height: size.height)
                trailing -= size.width + Self.detailGap
            }
            let leading = hidesPaneSymbol ? SettingsRowPlate.Variant.navigationInset + Self.bareTextInset : textLeading
            place(title, text, role: .title, from: leading, to: trailing)
        case .account(let text, let detailText, _, _, let picture):
            picture.frame = leadingFrame(side: Self.pictureSide)
            guard let detailText else {
                place(title, text, role: .account, from: textLeading, to: textTrailing)
                return
            }
            let width = NSAttributedString(string: detailText, attributes: attributes(.detail, selection, effectiveAppearance)).size().width
            let titleLimit = textTrailing - Self.detailGap - min(width, Self.detailMinimum)
            let titleEnd = place(title, text, role: .account, from: textLeading, to: titleLimit)
            place(detail, detailText, role: .detail, from: titleEnd + Self.detailGap, to: textTrailing)
        case .command(let text, let symbol):
            tile.frame = leadingFrame(side: Self.pictureSide)
            tile.fillColor = tileColour(effectiveAppearance)
            show(symbol, in: tile.frame, selection: .none)
            place(title, text, role: .title, from: textLeading, to: textTrailing)
        case .note(let text):
            layoutWrapping(text, button: nil)
        case .notice(let text, let button):
            layoutWrapping(text, button: button)
        }
    }

    /// Configures a non-template symbol so AppKit's table emphasis cannot override the supplied selection ink.
    private func show(_ symbol: NSImage?, in frame: CGRect, selection: Selection) {
        let ink = attributes(.symbol, selection, effectiveAppearance)[.foregroundColor] as? NSColor ?? .labelColor
        let tint = NSImage.SymbolConfiguration(paletteColors: [ink])
        let configuration = symbol?.symbolConfiguration.applying(tint) ?? tint
        var coloured = symbol?.withSymbolConfiguration(configuration)
        if let symbol, symbol.isTemplate, symbol.symbolConfiguration == NSImage.SymbolConfiguration() {
            // A drawn template glyph, which a symbol configuration leaves black: fill its shape in the ink.
            coloured = NSImage(size: symbol.size, flipped: false) { rect in
                symbol.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
        }
        coloured?.isTemplate = false
        glyph.image = coloured
        glyph.frame = frame
    }

    /// Places a single line at the row's baseline and returns its far edge.
    @discardableResult
    private func place(_ field: NSTextField, _ text: String, role: Role, from x: CGFloat, to trailing: CGFloat) -> CGFloat {
        var style = attributes(role, selection, effectiveAppearance)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = field.lineBreakMode
        style[.paragraphStyle] = paragraph
        let string = NSAttributedString(string: text, attributes: style)
        field.attributedStringValue = string
        let width = min(string.size().width.rounded(.up), max(trailing - x, 0))
        let padding = Self.fieldPadding
        field.frame = CGRect(x: x - padding, y: 0, width: width + padding * 2, height: field.intrinsicContentSize.height)
        field.frame.origin.y = ((Self.baseline - field.firstBaselineOffsetFromTop) * 2).rounded() / 2
        return x + width
    }

    /// A note is centered vertically. A notice fits its native action beneath the words.
    private func layoutWrapping(_ text: String, button: NSButton?) {
        title.attributedStringValue = NSAttributedString(string: text, attributes: attributes(.detail, selection, effectiveAppearance))
        let width = textTrailing - textLeading
        let buttonSize = button?.fittingSize ?? .zero
        let measured = title.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height
        let reserved = button == nil ? 0 : buttonSize.height + Self.noticeGap * 3
        let height = min(measured, max(bounds.height - reserved, 0))
        let top = button == nil ? (bounds.height - height) / 2 : Self.noticeGap
        title.frame = CGRect(x: textLeading, y: top, width: width, height: height)
        button?.frame = CGRect(x: textLeading - Self.actionInset, y: top + height + Self.noticeGap,
                               width: buttonSize.width, height: buttonSize.height)
    }
}

/// The navigation glyph uses the Settings palette on its opaque surface.
private final class SettingsNavigationGlyph: DecorativeImageView {
    /// Keeps AppKit from treating the glyph as a material overlay.
    override var allowsVibrancy: Bool { false }
}
