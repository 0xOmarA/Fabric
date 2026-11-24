package import AppKit

/// The frames of the C50 reaction picker's parts, measured from the top of its card.
nonisolated package struct ReactionPickerChromeLayout {
    /// The native card's established width and height.
    package static let size = CGSize(width: 344, height: 420)
    /// The region allocated to the category buttons.
    package static let categoryHeight: CGFloat = 40
    /// The preview region below the scroll document.
    package static let footerHeight: CGFloat = 40
    /// The search field's standard text size.
    package static let searchPointSize: CGFloat = 15
    /// The category symbols use 15 pt template images.
    package static let categorySymbolSize: CGFloat = 15
    /// The magnifying glass's point size.
    package static let searchSymbolSize: CGFloat = 14
    /// The search field's capsule inset.
    private static let searchInset: CGFloat = 12
    /// The height of the existing search box.
    private static let searchHeight: CGFloat = 36
    /// The field's text begins after the symbol.
    private static let searchTextStart: CGFloat = 34
    /// The field's inset from the box's trailing edge.
    private static let searchTextEnd: CGFloat = 10
    /// The native single-line text field's height.
    private static let searchFieldHeight: CGFloat = 20
    /// The gap between the search box and the scroll clip.
    private static let gridGap: CGFloat = 8

    /// The category actions.
    package let categories: CGRect
    /// The search field's border and symbol background.
    package let searchBox: CGRect
    /// The editable search field.
    package let search: CGRect
    /// The viewport of the measured grid.
    package let scroll: CGRect
    /// The preview and shortcode.
    package let footer: CGRect

    /// Measures the components in the same coordinate system that draws the chrome.
    package init(bounds: CGRect) {
        categories = CGRect(x: 0, y: 0, width: bounds.width, height: Self.categoryHeight)
        searchBox = CGRect(
            x: Self.searchInset, y: categories.maxY + Self.searchInset,
            width: max(bounds.width - Self.searchInset * 2, 0), height: Self.searchHeight)
        search = CGRect(
            x: searchBox.minX + Self.searchTextStart, y: searchBox.midY - Self.searchFieldHeight / 2,
            width: max(searchBox.width - Self.searchTextStart - Self.searchTextEnd, 0), height: Self.searchFieldHeight)
        footer = CGRect(x: 0, y: bounds.height - Self.footerHeight, width: bounds.width, height: Self.footerHeight)
        let top = searchBox.maxY + Self.gridGap
        scroll = CGRect(x: 0, y: top, width: bounds.width, height: max(footer.minY - top, 0))
    }
}

/// The C50 card, borders and search glyph behind the picker's controls.
package final class ReactionPickerChrome: NSView {
    /// The current appearance's card, lines and search treatment.
    package struct Ink {
        /// The card fill.
        let fill: NSColor
        /// The card outline and separators.
        let edge: NSColor
        /// The search field's border.
        let searchEdge: NSColor
        /// The search glyph's colour.
        let symbol: NSColor

        /// Supplies the palette resolved by the widget's host.
        package init(fill: NSColor, edge: NSColor, searchEdge: NSColor, symbol: NSColor) {
            self.fill = fill
            self.edge = edge
            self.searchEdge = searchEdge
            self.symbol = symbol
        }
    }

    /// The inside stroke and dividers.
    private static let edge: CGFloat = 1
    /// The card's rounded corners.
    private static let cardRadius: CGFloat = 8
    /// The search box's corners.
    private static let searchRadius: CGFloat = 6
    /// The search symbol's distance from the field edge.
    private static let symbolInset: CGFloat = 12
    /// The host's template search symbol.
    private let searchSymbol: NSImage?
    /// Resolves the palette in the current appearance.
    private let colours: () -> Ink

    /// Configures the decorative background behind the actual native controls.
    package init(searchSymbol: NSImage?, colours: @escaping () -> Ink) {
        self.searchSymbol = searchSymbol
        self.colours = colours
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Made in code.
    package required init?(coder: NSCoder) { nil }

    /// Draws down from the card's top.
    package override var isFlipped: Bool { true }

    /// The chrome leaves input to the category, search, grid and footer views.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Draws the same box and separators the controls use for their placement.
    package override func draw(_ dirtyRect: NSRect) {
        let layout = ReactionPickerChromeLayout(bounds: bounds)
        let ink = colours()
        let half = Self.edge / 2
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: Self.cardRadius, yRadius: Self.cardRadius)
        ink.fill.setFill()
        card.fill()
        ink.edge.setFill()
        CGRect(x: bounds.minX, y: layout.categories.maxY, width: bounds.width, height: Self.edge).fill()
        CGRect(x: bounds.minX, y: layout.footer.minY, width: bounds.width, height: Self.edge).fill()
        let box = NSBezierPath(roundedRect: layout.searchBox.insetBy(dx: half, dy: half), xRadius: Self.searchRadius, yRadius: Self.searchRadius)
        box.lineWidth = Self.edge
        ink.searchEdge.setStroke()
        box.stroke()
        if let searchSymbol {
            let size = searchSymbol.size
            let frame = CGRect(x: layout.searchBox.minX + Self.symbolInset, y: layout.searchBox.midY - size.height / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { @Sendable rect in
                searchSymbol.draw(in: rect)
                ink.symbol.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        ink.edge.setStroke()
        card.lineWidth = Self.edge
        card.stroke()
    }
}

/// The C50 icon strip whose selected underline follows the visible grid section.
package final class ReactionPickerCategories: NSView {
    /// The inside edge around the row of 15 pt icon buttons.
    private static let inset: CGFloat = 8
    /// The vertical inset around each button.
    private static let verticalInset: CGFloat = 4
    /// The actual controls, in the same order as the offered sections.
    private let buttons: [ActionButtonView]
    /// The names used to match the section that currently starts the scroll clip.
    private let names: [String]
    /// The underline that marks the current section.
    private let underline = NSView()
    /// The selected mark's thickness from the window's token.
    private let underlineHeight: CGFloat
    /// The selected mark's colour resolves again when appearance changes.
    private let tint: NSColor
    /// The current selection.
    package private(set) var active: String?
    /// Hears a click on an available category.
    package var onChoose: (String) -> Void = { _ in }

    /// Builds one native first-click button per offered section.
    package init(items: [StripItem], icon: NSColor, tint: NSColor, underlineHeight: CGFloat) {
        names = items.map(\.id)
        buttons = items.map { item in
            let button = ActionButtonView(frame: .zero)
            button.reach = .local
            button.isEnabled = item.isEnabled
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.image = item.image
            button.title = ""
            button.toolTip = item.title
            button.setAccessibilityLabel(item.title)
            button.cell?.setAccessibilityLabel(item.title)
            button.contentTintColor = icon
            return button
        }
        self.underlineHeight = underlineHeight
        self.tint = tint
        super.init(frame: .zero)
        underline.wantsLayer = true
        underline.setAccessibilityElement(false)
        underline.isHidden = true
        addSubview(underline)
        for (index, button) in buttons.enumerated() {
            button.target = self
            button.action = #selector(chosen(_:))
            button.tag = index
            addSubview(button)
        }
    }

    /// Made in code.
    package required init?(coder: NSCoder) { nil }

    /// The mark sits at the bottom of the top-down strip.
    package override var isFlipped: Bool { true }

    /// Shows the first complete visible section as the selected category.
    package func showActive(_ section: String?) {
        let active = section.flatMap { names.contains($0) ? $0 : nil }
        guard active != self.active else { return }
        self.active = active
        for (name, button) in zip(names, buttons) {
            button.setAccessibilitySelected(name == active)
        }
        needsLayout = true
    }

    /// The measured selection mark for the gallery and the native strip.
    package var indicatorFrame: CGRect? { underline.isHidden ? nil : underline.frame }

    /// Fits the buttons equally and centres the mark on its selected cell.
    package override func layout() {
        super.layout()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            underline.layer?.backgroundColor = tint.cgColor
        }
        let width = max(bounds.width - 2 * Self.inset, 0) / CGFloat(max(buttons.count, 1))
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(
                x: Self.inset + CGFloat(index) * width, y: Self.verticalInset,
                width: width, height: max(bounds.height - 2 * Self.verticalInset, 0))
        }
        guard let active, let index = names.firstIndex(of: active) else {
            underline.isHidden = true
            return
        }
        let frame = buttons[index].frame
        underline.frame = CGRect(x: frame.minX, y: bounds.maxY - underlineHeight, width: frame.width, height: underlineHeight)
        underline.isHidden = false
    }

    /// Resolves the underline again in light, dark, or increased contrast.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Tells the host which section the native button opens.
    @objc private func chosen(_ sender: NSButton) {
        guard names.indices.contains(sender.tag), sender.isEnabled else { return }
        onChoose(names[sender.tag])
    }
}

/// The C50 reaction preview with distinct name and generated shortcode.
package final class ReactionPickerFooter: NSView {
    /// The emoji in the 40 pt preview area.
    package static let glyphPointSize: CGFloat = 24
    /// The name is a readable Semibold caption.
    package static let namePointSize: CGFloat = 13
    /// The generated shortcode's regular text.
    package static let shortcodePointSize: CGFloat = 12
    /// The horizontal card inset.
    private static let inset: CGFloat = 12
    /// The glyph's frame preserves its aspect at this width.
    private static let glyphWidth: CGFloat = 32
    /// Gives each visible element its own room.
    private static let gap: CGFloat = 8

    /// The offered preview and its two different descriptions.
    nonisolated package struct Content: Equatable {
        /// The reaction's glyph.
        package let glyph: String
        /// Its readable name.
        package let name: String
        /// Its shortcode from the generated table, if present.
        package let shortcode: String?

        /// Pairs the user-visible name with the actual shortcode.
        package init(glyph: String, name: String, shortcode: String?) {
            self.glyph = glyph
            self.name = name
            self.shortcode = shortcode
        }
    }

    /// The two independently styled native labels.
    package let name = NSTextField(labelWithString: "")
    /// The shortcode has its own label and frame.
    package let shortcode = NSTextField(labelWithString: "")
    /// The emoji's centred glyph label.
    package let glyph = NSTextField(labelWithString: "")
    /// The preview currently shown.
    package private(set) var content: Content?

    /// Installs the distinct reaction-mode fonts and their resolved ink from the app.
    package init(glyphFont: NSFont, nameFont: NSFont, shortcodeFont: NSFont, nameInk: NSColor, shortcodeInk: NSColor) {
        super.init(frame: .zero)
        glyph.font = glyphFont
        glyph.alignment = .center
        name.font = nameFont
        name.textColor = nameInk
        shortcode.font = shortcodeFont
        shortcode.textColor = shortcodeInk
        for field in [glyph, name, shortcode] {
            field.lineBreakMode = .byTruncatingTail
            field.setAccessibilityElement(false)
            field.cell?.setAccessibilityElement(false)
            addSubview(field)
        }
    }

    /// Made in code.
    package required init?(coder: NSCoder) { nil }

    /// The preview is decorative alongside the accessible grid buttons.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Displays the current hovered or keyboard-selected reaction.
    package func show(_ content: Content?) {
        guard content != self.content else { return }
        self.content = content
        glyph.stringValue = content?.glyph ?? ""
        name.stringValue = content?.name ?? ""
        shortcode.stringValue = content?.shortcode ?? ""
        needsLayout = true
    }

    /// Gives the name and generated shortcode separate visible positions.
    package override func layout() {
        super.layout()
        let glyphHeight = glyph.fittingSize.height
        glyph.frame = CGRect(x: Self.inset, y: (bounds.height - glyphHeight) / 2, width: Self.glyphWidth, height: glyphHeight)
        let start = glyph.frame.maxX + Self.gap
        let available = max(bounds.width - start - Self.inset, 0)
        let shortcodeSize = shortcode.fittingSize
        let hasCode = !shortcode.stringValue.isEmpty
        let textGap = hasCode && !name.stringValue.isEmpty ? Self.gap : 0
        let codeWidth = hasCode ? min(shortcodeSize.width.rounded(.up), max(available - textGap, 0)) : 0
        let nameSize = name.fittingSize
        let nameWidth = min(nameSize.width.rounded(.up), max(available - codeWidth - textGap, 0))
        name.frame = CGRect(x: start, y: (bounds.height - nameSize.height) / 2, width: nameWidth, height: nameSize.height)
        shortcode.frame = CGRect(x: name.frame.maxX + textGap, y: (bounds.height - shortcodeSize.height) / 2, width: codeWidth, height: shortcodeSize.height)
    }
}
