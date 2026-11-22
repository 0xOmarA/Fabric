public import AppKit

/// A 28 pt disclosure that expands a group, responds to keyboard focus and uses the list's coordinated hover.
open class SpaceGroupDisclosure: NSView {
    /// The group shown by the header.
    private let title: String
    /// Collapsed groups respond to Right Arrow, expanded groups respond to Left Arrow.
    package var isCollapsed: Bool {
        didSet { updateAccessibility() }
    }
    /// The page toggles its group's contents.
    package var onClick: (() -> Void)?
    /// The page moves to an adjoining keyboard stop. True means down.
    package var onStep: ((Bool) -> Bool)?
    /// The focus ring matched to the disclosure's corners.
    private let focusRing: NSView
    /// Resolves the hover ink when the group moves between appearances.
    private let hoverInk: (NSAppearance) -> NSColor
    /// Resolves the held fill when the group moves between appearances.
    private let pressedInk: (NSAppearance) -> NSColor?
    /// Remembers the pointer press until release or until it leaves the target.
    private var pointerPress = ClickRelease()
    /// Whether the page currently puts hover over the header.
    package private(set) var isHovered = false

    /// Installs the grouped label content and its focus treatment.
    package init(
        title: String, row: NSView, collapsed: Bool, focusRing: NSView, hoverInk: @escaping (NSAppearance) -> NSColor,
        pressedInk: @escaping (NSAppearance) -> NSColor?
    ) {
        self.title = title
        self.isCollapsed = collapsed
        self.focusRing = focusRing
        self.hoverInk = hoverInk
        self.pressedInk = pressedInk
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = SpaceBrowserLayout.groupRadius
        layer?.cornerCurve = .continuous
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: SpaceBrowserLayout.rowHeight),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SpaceBrowserLayout.groupInset),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
        updateAccessibility()
        addSubview(focusRing)
    }

    /// Disclosure headers are built in code.
    public required init?(coder: NSCoder) { nil }

    /// Exposes the current group state with its title.
    private func updateAccessibility() {
        setAccessibilityLabel("\(title), \(isCollapsed ? "collapsed" : "expanded")")
    }

    /// The focus ring follows the entire disclosure.
    override public func layout() {
        super.layout()
        focusRing.frame = bounds
    }

    /// Whether the disclosure's keyboard focus ring is visible.
    package var showsKeyboardFocus: Bool { !focusRing.isHidden }

    /// A group with an activation action is a keyboard stop.
    override public var acceptsFirstResponder: Bool { onClick != nil }

    /// Reveals focus over the disclosure.
    override public func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusRing.isHidden = false }
        return accepted
    }

    /// Drops focus when it passes to another control.
    override public func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { focusRing.isHidden = true }
        return accepted
    }

    /// Space, Return and Enter toggle, Left and Right change disclosure and Up and Down move through the list.
    override public func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            let toggles = switch event.specialKey {
            case .carriageReturn?, .enter?: true
            case .leftArrow?: !isCollapsed
            case .rightArrow?: isCollapsed
            default: event.charactersIgnoringModifiers == " "
            }
            if toggles, let onClick {
                onClick()
                return
            }
            if event.specialKey == .upArrow, onStep?(false) == true { return }
            if event.specialKey == .downArrow, onStep?(true) == true { return }
            if [.leftArrow, .rightArrow].contains(event.specialKey) { return }
        }
        super.keyDown(with: event)
    }

    /// All parts of the group share the same hit target.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// Follows the hover chosen by the list's tracker.
    open func showHover(_ on: Bool) {
        guard on != isHovered else { return }
        isHovered = on
        applyPointerFill()
    }

    /// Refreshes the hover colour in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPointerFill()
    }

    /// Gives the held fill priority over hover while a click can still complete.
    private func applyPointerFill() {
        let ink = pointerPress.pressed ? pressedInk(effectiveAppearance) : (isHovered ? hoverInk(effectiveAppearance) : nil)
        layer?.backgroundColor = ink?.cgColor
    }

    /// The click starts without changing the expanded state.
    override public func mouseDown(with event: NSEvent) {
        pointerPress.press(inside: onClick != nil && contains(event))
        applyPointerFill()
    }

    /// Dragging out cancels this click even if the pointer later returns.
    override public func mouseDragged(with event: NSEvent) {
        guard pointerPress.pressed && !contains(event) else { return }
        pointerPress.press(inside: false)
        applyPointerFill()
    }

    /// Activates the disclosure only when an eligible click ends inside the header.
    override public func mouseUp(with event: NSEvent) {
        let activated = pointerPress.release(inside: contains(event))
        applyPointerFill()
        if activated { onClick?() }
    }

    /// Maps the pointer event to the whole header's target.
    private func contains(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// VoiceOver's press invokes the same change.
    override public func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }
}
