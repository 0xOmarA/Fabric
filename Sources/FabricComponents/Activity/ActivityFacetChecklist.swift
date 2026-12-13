package import AppKit

/// One filter option and its current state. The host decides which leaf IDs the choice affects.
package struct ActivityFacetOption {
    package var id: String
    /// Optional type glyph between the mark and the title.
    package var icon: NSImage?
    /// Explains how application-specific choices such as VIP determine membership.
    package var help: String?
    package var title: String
    package var state: NSControl.StateValue
    package var indentation: Int
    package var isEnabled: Bool
    package var expanded: Bool?

    /// Defines one stable choice, including its independent disclosure state.
    package init(id: String, title: String, state: NSControl.StateValue = .off, indentation: Int = 0, isEnabled: Bool = true, expanded: Bool? = nil, icon: NSImage? = nil, help: String? = nil) {
        self.id = id
        self.icon = icon
        self.help = help
        self.title = title
        self.state = state
        self.indentation = indentation
        self.isEnabled = isEnabled
        self.expanded = expanded
    }
}

/// Check and disclosure are separate native controls, including for a mixed parent.
package final class ActivityFacetChecklist: NSView {
    package var onCheck: (String) -> Void = { _ in }
    package var onDisclosure: (String) -> Void = { _ in }
    private let stack = NSStackView()
    private var choices: [String: Choice] = [:]
    private var ordered: [Choice] = []
    /// The result targeted by the arrows, independent of which options are checked.
    private var keyboardChoice: Choice? {
        didSet {
            oldValue?.isKeyboardChoice = false
            keyboardChoice?.isKeyboardChoice = true
        }
    }
    private var rowHeight: CGFloat = 26
    private weak var hostWindow: NSWindow?

    package override init(frame: CGRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Notification types")
    }

    package required init?(coder: NSCoder) { nil }

    /// A scrollable checklist starts at its first option when it extends below the viewport.
    package override var isFlipped: Bool { true }

    /// Stack subviews keep their insertion order. Newly expanded options belong just after
    /// their parent in the reading order, even if the other rows were created earlier.
    package override func accessibilityChildren() -> [Any]? {
        ordered.flatMap(\.visibleCells)
    }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hostWindow = newWindow
    }

    /// Reuses controls by ID so a checked filter keeps its own keyboard position.
    package func show(_ options: [ActivityFacetOption], style: ActivityFeedStyle = .system) {
        rowHeight = max(28, ceil(style.font(15).ascender - style.font(15).descender) + 6)
        let ids = Set(options.map(\.id))
        if let keyboardChoice, !ids.contains(keyboardChoice.id) { self.keyboardChoice = nil }
        for id in Array(choices.keys) where !ids.contains(id) {
            choices.removeValue(forKey: id)
        }
        let views = options.map { option in
            let choice = choices[option.id] ?? makeChoice(id: option.id)
            choice.show(option, style: style, height: rowHeight)
            return choice
        }
        if ordered != views {
            let focused = hostWindow?.firstResponder as? NSView
            let keepsFocus = focused.map { field in views.contains { field.isDescendant(of: $0) } } == true
            ordered.filter { !ids.contains($0.id) }.forEach(remove)
            for (index, view) in views.enumerated() {
                if index < stack.arrangedSubviews.count, stack.arrangedSubviews[index] === view { continue }
                if stack.arrangedSubviews.contains(view) { remove(view) }
                stack.insertArrangedSubview(view, at: index)
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            ordered = views
            if keepsFocus, hostWindow?.firstResponder !== focused { hostWindow?.makeFirstResponder(focused) }
        }
        invalidateIntrinsicContentSize()
    }

    /// The scope field keeps its insertion point as arrows move through the matching checkboxes.
    package func stepChoice(by step: Int) {
        guard step == 1 || step == -1 else { return }
        let index = keyboardChoice.flatMap { ordered.firstIndex(of: $0) }
        var next = (index ?? -1) + step
        while ordered.indices.contains(next) {
            let choice = ordered[next]
            if choice.isAvailable {
                keyboardChoice = choice
                choice.scrollToVisible(choice.bounds)
                return
            }
            next += step
        }
        if next < 0 { keyboardChoice = nil }
    }

    /// Starts a new result list at the top without carrying over a keyboard choice.
    package func resetChoice() {
        keyboardChoice = nil
        scroll(.zero)
    }

    /// With just one result, Return has an unambiguous target even without an arrow press.
    package func checkChoice() {
        let target = keyboardChoice ?? (ordered.count == 1 ? ordered.first : nil)
        if let target, target.isAvailable { onCheck(target.id) }
    }

    package override var intrinsicContentSize: CGSize {
        let height = CGFloat(ordered.count) * rowHeight + CGFloat(max(0, ordered.count - 1)) * stack.spacing
        return CGSize(width: NSView.noIntrinsicMetric, height: height)
    }

    /// Removes only views whose identities or positions actually changed.
    private func remove(_ view: Choice) {
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
    }

    private func makeChoice(id: String) -> Choice {
        let choice = Choice(id: id)
        choice.checkAction = { [weak self] in
            self?.keyboardChoice = nil
            self?.onCheck(id)
        }
        choice.disclosureAction = { [weak self] in self?.onDisclosure(id) }
        choices[id] = choice
        return choice
    }

    private final class Choice: NSView {
        /// Preserved across disclosure changes and pointer tracking.
        let id: String
        var checkAction: () -> Void = {}
        var disclosureAction: () -> Void = {}
        private let check = FacetButton(frame: .zero)
        /// Separate target for opening this option’s nested choices.
        private let disclosure = ActivityFacetControl(frame: .zero)
        /// Whether the keyboard can act on the same option as the pointer.
        var isAvailable: Bool { check.isEnabled }
        /// AppKit exposes the button cells to VoiceOver. Keep a hidden disclosure out of the list.
        var visibleCells: [NSCell] {
            [check, disclosure].filter { !$0.isHidden }.compactMap(\.cell)
        }
        /// Shows which option Return would toggle while the search field retains focus.
        var isKeyboardChoice: Bool {
            get { check.isKeyboardChoice }
            set { check.isKeyboardChoice = newValue }
        }
        private var indentation: CGFloat = 0
        private var rowHeight: CGFloat = 26

        /// Pairs each identity with one checkbox and one optional disclosure.
        init(id: String) {
            self.id = id
            super.init(frame: .zero)
            check.target = self
            check.action = #selector(toggled)
            disclosure.bezelStyle = .disclosure
            disclosure.setButtonType(.onOff)
            disclosure.isBordered = false
            disclosure.title = ""
            disclosure.imagePosition = .imageOnly
            disclosure.imageScaling = .scaleProportionallyDown
            disclosure.alignment = .center
            disclosure.reach = .local
            disclosure.target = self
            disclosure.action = #selector(disclosed)
            addSubview(check)
            addSubview(disclosure)
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: CGSize { CGSize(width: NSView.noIntrinsicMetric, height: rowHeight) }

        /// Updates the two independent hit targets and their mirrored layout.
        func show(_ item: ActivityFacetOption, style: ActivityFeedStyle, height: CGFloat) {
            rowHeight = height
            indentation = CGFloat(max(0, item.indentation)) * 16
            check.show(item, style: style)
            disclosure.isHidden = item.expanded == nil
            let expanded = item.expanded == true
            let title = expanded ? "Collapse \(item.title)" : "Expand \(item.title)"
            disclosure.setAccessibilityLabel(title)
            disclosure.cell?.setAccessibilityLabel(title)
            disclosure.state = expanded ? .on : .off
            disclosure.hoverInk = style.hover
            disclosure.contentTintColor = style.metadata
            let symbol = NSImage(systemSymbolName: expanded ? "chevron.up" : "chevron.down", accessibilityDescription: nil)
            disclosure.image = symbol?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let hasDisclosure = !disclosure.isHidden
            let gap: CGFloat = hasDisclosure ? 40 : 0
            let rtl = userInterfaceLayoutDirection == .rightToLeft
            let width = max(0, bounds.width - indentation - gap)
            check.frame = CGRect(x: rtl ? gap : indentation, y: 0, width: width, height: bounds.height)
            disclosure.frame = CGRect(x: rtl ? 14 : bounds.width - 42, y: 0, width: 28, height: bounds.height)
        }

        @objc private func toggled() { checkAction() }
        @objc private func disclosed() { disclosureAction() }
    }
}

/// The checkbox and its disclosure use separate click targets, including when a picker covers them.
class ActivityFacetControl: ActionButtonView {
    /// Window whose content view resolves the pointer position in native coordinates.
    private weak var hostWindow: NSWindow?
    /// Fill for the active hit region, including an independently hovered disclosure.
    var hoverInk = NSColor.clear
    /// Highlights the arrow-key destination even when the pointer is elsewhere.
    var isKeyboardChoice = false {
        didSet { if oldValue != isKeyboardChoice { needsDisplay = true } }
    }
    /// Whether this control currently owns the pointer within the row.
    private(set) var hovered = false {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }

    /// Tracks only the visible portion as the checklist scrolls.
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self))
    }

    /// Filter controls are built from the current choices in code.
    required init?(coder: NSCoder) { nil }

    /// Checks the actual hit on entry because the disclosure shares the row.
    override func mouseEntered(with event: NSEvent) { follow(event) }
    /// Rechecks the destination when crossing a child control inside the row.
    override func mouseMoved(with event: NSEvent) { follow(event) }
    /// Clears only pointer feedback, leaving a keyboard choice visible.
    override func mouseExited(with event: NSEvent) { hovered = false }

    /// Drops stale hover when the picker detaches and follows its next host window.
    override func viewWillMove(toWindow window: NSWindow?) {
        hostWindow = window
        if window == nil { hovered = false }
        super.viewWillMove(toWindow: window)
    }

    /// Tests in window coordinates so the flipped checklist cannot highlight the opposite row.
    private func follow(_ event: NSEvent) {
        // hitTest takes the coordinates of the content view's parent. Converting to the
        // flipped popover first would test the row mirrored across the middle of the card.
        let hit = hostWindow?.contentView?.hitTest(event.locationInWindow)
        hovered = isEnabled && hit?.isDescendant(of: self) == true
    }

    /// Offers a pointing hand only over an enabled choice.
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    /// Distinguishes the disclosure’s rounded target and outlines the keyboard choice.
    override func draw(_ dirtyRect: NSRect) {
        if hovered || isKeyboardChoice || cell?.isHighlighted == true {
            hoverInk.setFill()
            if bezelStyle == .disclosure {
                NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
            } else {
                bounds.fill()
            }
        }
        if isKeyboardChoice {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 4, yRadius: 4).stroke()
        }
        if bezelStyle == .disclosure { super.draw(dirtyRect) }
    }
}

/// One button owns the mark, glyph, label and remaining row width. AppKit's switch cell only tracks its intrinsic label.
private final class FacetButton: ActivityFacetControl {
    /// The selected, mixed or empty checkbox decoration.
    private let mark = NSImageView()
    /// An optional notification-type symbol following the mark.
    private let glyph = NSImageView()
    /// Displays the title inside the shared click target.
    private let label = ActivityFilterLabel(labelWithString: "")
    /// Explicit guidance to show in place of the fallback for a truncated title.
    private var help: String?

    /// Makes all three decorations part of one accessible button.
    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryChange)
        isBordered = false
        reach = .local
        setAccessibilityRole(.checkBox)
        cell?.setAccessibilityRole(.checkBox)
        label.lineBreakMode = .byTruncatingTail
        for part in [mark as NSView, glyph, label] {
            part.setAccessibilityElement(false)
            addSubview(part)
        }
    }

    /// Filter rows are constructed from the current account’s choices.
    required init?(coder: NSCoder) { nil }

    /// Updates the drawing and native checkbox value together.
    func show(_ option: ActivityFacetOption, style: ActivityFeedStyle) {
        title = option.title
        help = option.help
        label.stringValue = option.title
        label.font = style.font(15)
        label.textColor = style.ink
        glyph.image = option.icon
        glyph.contentTintColor = style.ink
        glyph.imageScaling = .scaleProportionallyUpOrDown
        hoverInk = style.hover
        isEnabled = option.isEnabled
        allowsMixedState = true
        state = option.state
        setAccessibilityLabel(option.title)
        cell?.setAccessibilityLabel(option.title)
        setAccessibilityValue(NSNumber(value: option.state == .mixed ? 2 : option.state.rawValue))
        let palette = ChoiceMarkPalette(on: style.checkboxChecked, off: style.checkboxFill, edge: style.checkboxEdge, ink: style.checkboxFill)
        let variant = ChoiceMarkVariant.preferences(.checkbox)
        mark.image = option.state == .mixed ? ChoiceMarkView.mixedImage(for: variant, palette: palette)
            : ChoiceMarkView.image(for: variant, isOn: option.state == .on, palette: palette)
        needsLayout = true
        needsDisplay = true
    }

    /// How far the label sits above the row's middle.
    private static let labelLift: CGFloat = 0.5

    /// Positions the mark, symbol and label in leading-to-trailing order.
    override func layout() {
        super.layout()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
            view.frame = CGRect(x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
                                width: width, height: height)
        }
        place(mark, leading: 16, width: 13, height: 13)
        place(glyph, leading: 41, width: 20, height: 20)
        let start: CGFloat = glyph.image == nil ? 42 : 67
        place(label, leading: start, width: max(0, bounds.width - start - 8), height: label.intrinsicContentSize.height)
        // Slack's labels sit half a point above the row's middle.
        label.frame.origin.y += isFlipped ? -Self.labelLift : Self.labelLift
        let tip = help ?? (label.intrinsicContentSize.width > label.frame.width ? title : nil)
        if toolTip != tip { toolTip = tip }
    }

    /// Routes clicks on decorative subviews and trailing whitespace to the same control.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
}

/// Draws the normal menu typeface with grayscale antialiasing in the card's transparent child window.
package final class ActivityFilterLabel: NSTextField {
    /// Keep the letter strokes at their designed weight when the window uses a transparent backing store.
    package override func draw(_ dirtyRect: NSRect) {
        Self.drawMenuText { super.draw(dirtyRect) }
    }

    /// Matches the labels and controls drawn together on a transparent menu surface.
    package static func drawMenuText(_ draw: () -> Void) {
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        context?.setAllowsFontSmoothing(false)
        draw()
    }
}
