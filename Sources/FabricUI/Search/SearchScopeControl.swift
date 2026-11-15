package import AppKit
internal import FabricStrings

/// The results card's scope control (DESIGN.md 3.6.3): Slack's search filters are its own chips, never a system
/// control (`search/021`, `search/023`, `search/024`), so the scope is two of them drawn by Fabric, "Everywhere" and "In
/// #design-review", 8 pt apart. The chosen chip is filled as Slack fills an active filter; a click on the other chooses
/// it and sends the control's action. VoiceOver reads the chips as one radio group.
///
/// ```swift
/// scope.show(labels: SearchWords.scopeSegments(conversation: name), privateName: nil, selected: 0)
/// scope.target = self
/// scope.action = #selector(scopeClicked(_:))
/// ```
package final class SearchScopeControl: NSControl {
    /// The space between the chips.
    static let gap: CGFloat = 8
    /// The chips, "Everywhere" first.
    package private(set) var chips: [SearchScopeChip] = []
    /// The chosen chip's index.
    package var selectedSegment = 0 {
        didSet { chips.enumerated().forEach { $0.element.isChosen = $0.offset == selectedSegment } }
    }

    /// No chips yet.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 200, height: SearchScopeChip.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
    }

    /// Controls are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// How many chips show.
    package var segmentCount: Int {
        chips.count
    }

    /// Shows a chip per label, the one at `selected` chosen; the second label's `privateName`, when it is a private
    /// room's, is drawn with the padlock before it.
    package func show(labels: [String], privateName: String?, selected: Int) {
        while chips.count > labels.count {
            chips.removeLast().removeFromSuperview()
        }
        while chips.count < labels.count {
            let chip = SearchScopeChip()
            chip.target = self
            chip.action = #selector(chipClicked(_:))
            addSubview(chip)
            chips.append(chip)
        }
        for (index, label) in labels.enumerated() {
            chips[index].show(label, privateName: index == 1 ? privateName : nil)
        }
        // VoiceOver reads a button through its cell: the group lists the chips' cells, each naming the group as its
        // parent, so out of process every chip is pressed and is listed by the element it names.
        let cells = chips.compactMap(\.cell)
        for cell in cells {
            cell.setAccessibilityParent(self)
        }
        setAccessibilityChildren(cells)
        selectedSegment = min(max(selected, 0), max(labels.count - 1, 0))
        needsLayout = true
    }

    /// The words chip `index` shows, as VoiceOver reads them.
    package func label(forSegment index: Int) -> String? {
        chips.indices.contains(index) ? chips[index].label : nil
    }

    /// As wide as the chips side by side.
    override package func sizeToFit() {
        setFrameSize(CGSize(width: fittingWidth, height: SearchScopeChip.height))
    }

    /// The chips' widths and the gaps between them.
    package var fittingWidth: CGFloat {
        chips.reduce(0) { $0 + $1.fittingWidth } + Self.gap * CGFloat(max(chips.count - 1, 0))
    }

    /// The chips from the leading edge; when the control is narrower than they want, the last one gives way, its words
    /// cut at their end.
    override package func layout() {
        super.layout()
        var x: CGFloat = 0
        for (index, chip) in chips.enumerated() {
            let room = bounds.width - x - Self.gap * CGFloat(chips.count - 1 - index)
            let width = index == chips.count - 1 ? min(chip.fittingWidth, max(room, 0)) : chip.fittingWidth
            chip.frame = CGRect(x: x, y: 0, width: width, height: SearchScopeChip.height)
            x += width + Self.gap
        }
    }

    /// A chip was clicked: it is chosen and the control's action is sent.
    @objc private func chipClicked(_ sender: SearchScopeChip) {
        guard let index = chips.firstIndex(of: sender) else {
            return
        }
        selectedSegment = index
        sendAction(action, to: target)
    }

    /// The control's name for VoiceOver.
    override package func accessibilityLabel() -> String? {
        L10n.searchScopeLabel()
    }
}

/// One chip of the scope control, as Slack draws a search filter: 28 pt, radius 6, 10 pt side padding, its words in 13 pt
/// Semibold. Unchosen it sits on `cardBackground` with a 1 pt `controlEdge` and `bodyText` words, `rowHover` under the
/// pointer; chosen it is filled with `filterChipChosen` and its words are `filterChipChosenText`. The hover follows the
/// click rule (`PointerHover`): the chip lights only where a click would reach it, never under the suggestions panel
/// where it lies over the chips in a narrow window. As a window button (`KeyStopButton`) it shows the pointing hand.
package final class SearchScopeChip: KeyStopButton, PointerHoverable {
    /// The chip's height.
    package static let height: CGFloat = 28
    /// The radius.
    package static let radius: CGFloat = 6
    /// The side padding, to the words' ink.
    static let padding: CGFloat = 10
    /// The label's own inset before its ink.
    static let labelInset: CGFloat = 2
    /// The widest a chip is: longer words are cut at their end.
    package static let maximumWidth: CGFloat = 160
    /// The words' type.
    static var font: NSFont {
        FabricFont.font(size: 13, weight: .semibold, design: .standard)
    }

    /// The words.
    package let words = NSTextField(labelWithString: "")
    /// The words as VoiceOver reads them.
    package private(set) var label = ""
    /// The private room's name the padlock leads, if any.
    private var privateName: String?
    /// Whether the chip is the chosen scope.
    package var isChosen = false {
        didSet {
            setVoiceOverValue(isChosen)
            needsLayout = true
        }
    }
    /// Whether the pointer is over the chip where a click would reach it.
    package private(set) var isHovered = false {
        didSet { needsLayout = true }
    }
    /// The hover: only where the pointer is over the chip and a click there would reach it.
    private let pointerHover = PointerHover()
    /// The outline.
    private let edge = InsideEdgeLayer()

    /// An empty chip.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: Self.height))
        pointerHover.install(on: self)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edge)
        words.lineBreakMode = .byTruncatingTail
        words.cell?.truncatesLastVisibleLine = true
        words.maximumNumberOfLines = 1
        words.hideFromVoiceOver()
        addSubview(words)
        setVoiceOverRole(.radioButton)
    }

    /// Chips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text`, with the padlock before `privateName` when it is a private room's.
    func show(_ text: String, privateName: String?) {
        label = text
        self.privateName = privateName
        setVoiceOverLabel(text)
        toolTip = text
        needsLayout = true
    }

    /// The words' width with the padding, at most `maximumWidth`.
    var fittingWidth: CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font]
        let string = privateName.map { SearchLockText.text(label, name: $0, attributes: attributes) } ?? NSAttributedString(string: label, attributes: attributes)
        return min((string.size().width + 2 * Self.padding).rounded(.up), Self.maximumWidth)
    }

    /// Shows or drops the hover fill as the pointer hover changed: one look change, one layout of this chip.
    package func pointerHoverChanged(_ hovered: Bool) {
        HoverWork.lookChanges += 1
        isHovered = hovered
    }

    /// Follows the pointer over the chip's bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }

    /// The words centred on the chip's height, and the colours in the chip's appearance.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let ink = FabricColor.resolved(isChosen ? .filterChipChosenText : .bodyText, in: appearance).color
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
        words.attributedStringValue =
            privateName.map { SearchLockText.text(label, name: $0, attributes: attributes) } ?? NSAttributedString(string: label, attributes: attributes)
        words.sizeToFit()
        let inset = Self.padding - Self.labelInset
        let width = max(bounds.width - 2 * inset, 0)
        words.frame = CGRect(x: inset, y: ((bounds.height - words.frame.height) / 2).rounded(), width: min(words.frame.width, width), height: words.frame.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fill: ColourRole = isChosen ? .filterChipChosen : isHovered ? .rowHover : .cardBackground
        layer?.backgroundColor = FabricColor.resolved(fill, in: appearance).color.cgColor
        edge.place(in: bounds, radius: Self.radius, width: 1, colour: isChosen ? nil : FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The focus ring follows the chip's corners.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}
