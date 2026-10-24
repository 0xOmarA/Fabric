package import AppKit

/// One button of a content card or an empty state: its title, its role and what it does.
@MainActor
package struct CardButton {
    /// The title.
    package let title: String
    /// Whether the button is the card's primary one, an ordinary one, or destructive.
    package let role: CardButtonRole
    /// What the button does.
    package let action: () -> Void

    /// A button.
    package init(title: String, role: CardButtonRole, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }
}

/// The role of a card's or empty state's button.
nonisolated package enum CardButtonRole: Sendable, Hashable, CaseIterable {
    /// The primary action: the trailing button. It takes no key equivalent: an inline card never takes Return from the
    /// composer (DESIGN.md 3.20).
    case primary
    /// An ordinary action.
    case secondary
    /// A destructive action: red text.
    case destructive
}

/// What a content card says.
@MainActor
package struct ContentCardContent {
    /// The leading symbol.
    package let symbol: SymbolRole
    /// The title.
    package let title: String
    /// The secondary body, when the card says more than its title (a verification request's card is its title alone).
    package let body: String?
    /// The buttons, leading to trailing; the primary one is the trailing one.
    package let buttons: [CardButton]

    /// A card's content.
    package init(symbol: SymbolRole, title: String, body: String?, buttons: [CardButton]) {
        self.symbol = symbol
        self.title = title
        self.body = body
        self.buttons = buttons
    }
}

/// A content-layer card (DESIGN.md C20): a `quaternarySystemFill` fill with 12 pt continuous corners, at most 520 pt
/// wide, padded 12 vertically and 16 horizontally; a 17 pt symbol leading, a 13 semibold title, 12 regular secondary
/// body, then regular push buttons trailing with the primary one last. Increase Contrast adds a 1 pt `separatorColor`
/// border. Used for the tier-3 health card, the identity-change notice, a verification request and a server notice;
/// never glass.
///
/// ```swift
/// let card = ContentCardView(content: content, options: displayOptions.options)
/// card.frame.size = card.fittingSize(forWidth: transcriptWidth - 40)
/// ```
package final class ContentCardView: NSView {
    /// The leading symbol.
    package let symbolView = NSImageView()
    /// The title.
    package let titleField: NSTextField
    /// The body, when there is one.
    package let bodyField: NSTextField?
    /// The buttons, in order.
    package let buttonViews: [NSButton]
    /// The actions of the buttons, by index.
    private let actions: [() -> Void]
    /// The display options the border follows.
    package var options: DisplayOptions {
        didSet { updateLayer() }
    }

    /// The symbol's size.
    package static let symbolPointSize: CGFloat = 17
    /// The vertical padding.
    package static let paddingV: CGFloat = 12
    /// The horizontal padding.
    package static let paddingH: CGFloat = 16
    /// The gap between the symbol and the text, and between buttons.
    package static let gap: CGFloat = 12
    /// The title's size.
    package static var titleFont: NSFont {
        FabricFont.font(size: 13, weight: .semibold, design: .standard)
    }

    /// A card showing `content`.
    package init(content: ContentCardContent, options: DisplayOptions = DisplayOptionsSource.shared.options) {
        self.options = options
        titleField = NSTextField(wrappingLabelWithString: content.title)
        bodyField = content.body.map(NSTextField.init(wrappingLabelWithString:))
        buttonViews = content.buttons.map { button in
            let view = NSButton(title: button.title, target: nil, action: nil)
            view.bezelStyle = .push
            view.controlSize = .regular
            if button.role == .destructive {
                view.hasDestructiveAction = true
            }
            return view
        }
        actions = content.buttons.map(\.action)
        super.init(frame: CGRect(x: 0, y: 0, width: FabricMetric.contentCardMaximumWidth, height: 80))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.contentCardRadius]
        layer?.cornerCurve = .continuous
        symbolView.image = FabricSymbol.image(content.symbol, pointSize: Self.symbolPointSize)
        symbolView.contentTintColor = FabricColor.color(.secondaryLabel)
        titleField.font = Self.titleFont
        titleField.textColor = FabricColor.color(.label)
        bodyField?.font = FabricFont.font(.rowPreview)
        bodyField?.textColor = FabricColor.color(.secondaryLabel)
        for view in [symbolView, titleField] + [bodyField].compactMap(\.self) + buttonViews {
            addSubview(view)
        }
        for (index, view) in buttonViews.enumerated() {
            view.tag = index
            view.target = self
            view.action = #selector(press(_:))
        }
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.title)
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The card draws its fill and border through its layer.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Fills the card and draws the border under Increase Contrast.
    override package func updateLayer() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: options.contrast)
        layer?.backgroundColor = FabricColor.resolved(.contentCardFill, in: appearance).color.cgColor
        let bordered = options.contrast == .increased || appearance.isHighContrast
        layer?.borderWidth = bordered ? 1 : 0
        layer?.borderColor = FabricColor.resolved(.separator, in: appearance).color.cgColor
    }

    /// The card's height when laid out `width` points wide (at most 520).
    package func fittingSize(forWidth width: CGFloat) -> CGSize {
        let cardWidth = min(width, FabricMetric.contentCardMaximumWidth)
        let textWidth = textColumnWidth(cardWidth: cardWidth)
        titleField.preferredMaxLayoutWidth = textWidth
        bodyField?.preferredMaxLayoutWidth = textWidth
        let buttonsHeight = buttonViews.map(\.fittingSize.height).max() ?? 0
        let textHeight = titleField.fittingSize.height + (bodyField.map { Self.titleToBody + $0.fittingSize.height } ?? 0)
        let height = Self.paddingV * 2 + max(textHeight, Self.symbolPointSize, buttonsHeight)
        return CGSize(width: cardWidth, height: height)
    }

    /// The space between the title and the body.
    package static let titleToBody: CGFloat = 2

    /// Lays out the symbol, the text column and the buttons.
    override package func layout() {
        super.layout()
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let textWidth = textColumnWidth(cardWidth: bounds.width)
        var trailing = bounds.width - Self.paddingH
        var buttonFrames: [CGRect] = []
        for view in buttonViews.reversed() {
            let size = view.fittingSize
            trailing -= size.width
            buttonFrames.insert(CGRect(x: trailing, y: (bounds.height - size.height) / 2, width: size.width, height: size.height), at: 0)
            trailing -= Self.gap
        }
        let symbolFrame = CGRect(
            x: Self.paddingH, y: bounds.height - Self.paddingV - Self.symbolPointSize - 1, width: Self.symbolPointSize + 2,
            height: Self.symbolPointSize + 2)
        let textX = symbolFrame.maxX + Self.gap
        let titleHeight = titleField.fittingSize.height
        let bodyHeight = bodyField?.fittingSize.height ?? 0
        let titleFrame = CGRect(x: textX, y: bounds.height - Self.paddingV - titleHeight, width: textWidth, height: titleHeight)
        let bodyFrame = CGRect(x: textX, y: titleFrame.minY - Self.titleToBody - bodyHeight, width: textWidth, height: bodyHeight)
        let mirror: (CGRect) -> CGRect = { frame in
            rightToLeft ? CGRect(x: self.bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame
        }
        symbolView.frame = mirror(symbolFrame)
        titleField.frame = mirror(titleFrame)
        bodyField?.frame = mirror(bodyFrame)
        for (view, frame) in zip(buttonViews, buttonFrames) {
            view.frame = mirror(frame)
        }
    }

    /// The width of the title and body column in a card `cardWidth` wide.
    private func textColumnWidth(cardWidth: CGFloat) -> CGFloat {
        let buttons = buttonViews.map(\.fittingSize.width).reduce(0, +) + CGFloat(buttonViews.count) * Self.gap
        return max(40, cardWidth - Self.paddingH * 2 - Self.symbolPointSize - 2 - Self.gap - buttons)
    }

    /// Runs the action of the pressed button.
    @objc private func press(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else {
            return
        }
        actions[sender.tag]()
    }
}
