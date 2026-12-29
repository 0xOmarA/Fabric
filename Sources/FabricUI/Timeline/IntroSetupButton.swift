internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// The foreword and the measured row use exactly the same breakpoints, including in a split conversation.
nonisolated struct IntroSetupCard: Equatable {
    let step: IntroSetup
    let frame: CGRect
    var compact = false

    static func layout(_ steps: [IntroSetup], x: CGFloat, after bottom: CGFloat, width: CGFloat, available height: CGFloat?, compact: Bool) -> [Self] {
        guard !steps.isEmpty else { return [] }
        let gap: CGFloat = compact ? 8 : 16
        let y = ceil(bottom + (compact ? 12 : 16))
        let available = floor((width + gap) / CGFloat(steps.count) - gap)
        let stacked = available < (compact ? 122 : 140)
        let side = min(stacked ? max(0, width) : available, compact ? 132 : 224)
        let room = floor((height ?? .infinity) - (y - bottom))
        let cardHeight = compact ? 32 : stacked ? 44 : min(84, max(44, room))
        return steps.enumerated().map { index, step in
            let left = x + (stacked ? 0 : CGFloat(index) * (side + gap))
            let top = y + (stacked ? CGFloat(index) * (cardHeight + 8) : 0)
            return Self(step: step, frame: CGRect(x: left, y: top, width: side, height: cardHeight), compact: compact)
        }
    }

    /// Keep the illustrated welcome for a new room and use the usual
    /// secondary actions after a conversation starts.
    @MainActor
    func makeButton() -> ActionButtonView {
        guard compact else { return IntroSetupButton(step: step) }
        let button = SidebarOutlinedButton(title: step == .invite ? L10n.detailsAddPeople() : L10n.detailsAddTopic())
        if let symbol = FabricSymbol.image(SymbolUse(step == .invite ? .personBadgePlus : .pencil, 14)) {
            button.leadingGlyph = (symbol, 15, 6)
        }
        button.identifier = NSUserInterfaceItemIdentifier(step == .invite ? "fabric.part.intro-people" : "fabric.part.intro-topic")
        button.activatesFocusedReturn = true
        button.keyboardNavigation = { [weak button] in
            guard let button else { return false }
            return ShellWindow.keyboardNavigation(for: button)
        }
        return button
    }
}

/// Keep the artwork beside the label and the action stationary under the pointer.
final class IntroSetupButton: KeyStopButton, PointerHoverable {
    let step: IntroSetup
    private let hover = PointerHover(animates: false)
    private let artwork: NSImage?
    private let label: String
    private var hovered = false

    override var isFlipped: Bool { true }

    init(step: IntroSetup) {
        self.step = step
        label = step == .invite ? L10n.detailsAddPeople() : L10n.detailsAddTopic()
        let resource = step == .invite ? "intro-people" : "intro-topic"
        artwork = SymbolCatalogue.bundle?.image(forResource: NSImage.Name(resource))
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.part." + resource)
        title = ""
        isBordered = false
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        activatesFocusedReturn = true
        setVoiceOverLabel(label)
        hover.install(on: self)
    }

    required init?(coder: NSCoder) { nil }

    func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let dark = appearance.isDark
        let fill: UInt32 = switch (step, dark) {
        case (.invite, true): 0x200221
        case (.topic, true): 0x03313A
        case (.invite, false): 0xF5EBF7
        case (.topic, false): 0xE4F6F6
        }
        let radius = min(12, max(8, bounds.height / 6))
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        SRGBValue(hex: fill).color.setFill()
        frame.fill()
        let ink = FabricColor.color(.bodyText)
        let edge: CGFloat = appearance.isHighContrast ? 0.8 : hovered ? 0.45 : 0.18
        ink.withAlphaComponent(edge).setStroke()
        frame.stroke()
        NSGraphicsContext.saveGraphicsState()
        frame.addClip()
        let font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        style.alignment = rtl ? .right : .left
        let inset: CGFloat = 14
        let line = ceil(font.ascender - font.descender) + 2
        // Leave the text intact first. When space is tight, let the art shrink
        // away without changing the action's width or moving its label.
        let needed = ceil((label as NSString).size(withAttributes: [.font: font]).width)
        var textWidth = max(0, bounds.width - 2 * inset)
        if let artwork {
            let space = min(textWidth - needed, bounds.height * 1.12)
            if space > 40 {
                let height = space * artwork.size.height / artwork.size.width
                let x = rtl ? bounds.minX : bounds.maxX - space
                let y = step == .topic ? bounds.maxY - height : bounds.midY - height / 2
                artwork.draw(in: CGRect(x: x, y: y, width: space, height: height), from: .zero, operation: .sourceOver,
                             fraction: min(1, (space - 40) / 20), respectFlipped: true, hints: nil)
                textWidth -= space
            }
        }
        let x = rtl ? bounds.maxX - inset - textWidth : inset
        (label as NSString).draw(in: CGRect(x: x, y: bounds.midY - line / 2, width: textWidth, height: line),
            withAttributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
        if isHighlighted || hovered {
            ink.withAlphaComponent(isHighlighted ? 0.13 : 0.05).setFill()
            frame.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
