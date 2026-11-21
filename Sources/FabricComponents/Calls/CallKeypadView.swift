package import AppKit

/// One available key, its VoiceOver name and the call's request for it.
package struct CallKeypadKey {
    /// The character printed on the key and recognized from the keyboard.
    let character: Character
    /// The spoken name of a symbol where it differs from the printed character.
    let spoken: String?
    /// The caller's authorized action.
    let perform: () -> Void

    /// Describes a keypad button.
    package init(_ character: Character, spoken: String? = nil, perform: @escaping () -> Void) {
        self.character = character
        self.spoken = spoken
        self.perform = perform
    }
}

/// The 3.25.5 telephone keypad laid out in a native popover.
package final class CallKeypadView: NSView {
    /// The keys and the native buttons that represent them.
    private let keys: [CallKeypadKey]
    /// The native buttons indexed by their glyph.
    private var buttons: [Character: NSButton] = [:]
    /// The opaque menu colour keeps the native key caps independent of the call beneath.
    private let background: (NSAppearance) -> NSColor
    /// Dismisses the transient keypad through the host's native Cancel action.
    private let cancel: () -> Void
    /// The popover's window, supplied by AppKit when it attaches the keypad.
    private weak var containingWindow: NSWindow?

    /// Creates a keypad from the authorized tone actions supplied by the call.
    package init(
        keys: [CallKeypadKey], title: String, font: NSFont,
        background: @escaping (NSAppearance) -> NSColor, cancel: @escaping () -> Void = {}, makeButton: () -> NSButton
    ) {
        self.keys = keys
        self.background = background
        self.cancel = cancel
        super.init(frame: .zero)
        wantsLayer = true
        paint()
        let controls = keys.map { key in
            let button = makeButton()
            button.title = String(key.character)
            button.target = self
            button.action = #selector(pressed(_:))
            button.bezelStyle = .flexiblePush
            button.font = font
            button.focusRingType = .exterior
            (button as? ActionButtonView)?.keyboardNavigation = { true }
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: CallKeypadMetrics.keySide).isActive = true
            button.heightAnchor.constraint(equalToConstant: CallKeypadMetrics.keySide).isActive = true
            button.setAccessibilityIdentifier("keypad." + String(key.character))
            if let spoken = key.spoken {
                button.setAccessibilityLabel(spoken)
                button.cell?.setAccessibilityLabel(spoken)
                button.toolTip = spoken
            }
            buttons[key.character] = button
            return button
        }
        let rows = stride(from: 0, to: controls.count, by: CallKeypadMetrics.columns).map { start in
            Array(controls.dropFirst(start).prefix(CallKeypadMetrics.columns))
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = CallKeypadMetrics.gap
        grid.columnSpacing = CallKeypadMetrics.gap
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor, constant: CallKeypadMetrics.inset),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -CallKeypadMetrics.inset),
            grid.topAnchor.constraint(equalTo: topAnchor, constant: CallKeypadMetrics.inset),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -CallKeypadMetrics.inset),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier("keypad")
    }

    /// Refreshes the menu colour when the popover switches appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Paints a full-width plate beneath the native buttons.
    private func paint() {
        layer?.backgroundColor = background(effectiveAppearance).cgColor
    }

    /// The keypad requires its authorized actions.
    package required init?(coder: NSCoder) { nil }

    /// The native button for this printed character.
    package func key(_ character: Character) -> NSButton? {
        buttons[character]
    }

    /// Retains the popover's focus route while AppKit keeps the view attached.
    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        containingWindow = newWindow
    }

    /// Gives typed digits to the keypad while it has focus.
    override package var acceptsFirstResponder: Bool { true }

    /// The authorized commands that match the typed characters each run once.
    override package func keyDown(with event: NSEvent) {
        let matches = (event.charactersIgnoringModifiers ?? "").compactMap { character in
            keys.first { $0.character == character }
        }
        if matches.isEmpty {
            interpretKeyEvents([event])
        } else {
            matches.forEach { $0.perform() }
        }
    }

    /// The first Tab enters the keys and the native window traverses their loop.
    override package func insertTab(_ sender: Any?) {
        moveFocus(by: 1)
    }

    /// Shift-Tab reaches the preceding key, wrapping with the other stops.
    override package func insertBacktab(_ sender: Any?) {
        moveFocus(by: -1)
    }

    /// AppKit's Cancel command reaches the same close action from the keypad and its keys.
    override package func cancelOperation(_ sender: Any?) {
        cancel()
    }

    /// Advances through the active keys when AppKit sends an insertion command to the keypad itself.
    private func moveFocus(by direction: Int) {
        let ordered = keys.compactMap { buttons[$0.character] }
        guard let window = containingWindow, !ordered.isEmpty else { return }
        let previous = ordered.firstIndex { $0 === window.firstResponder }
        let target = previous.map { ($0 + direction + ordered.count) % ordered.count } ?? (direction > 0 ? 0 : ordered.count - 1)
        window.makeFirstResponder(ordered[target])
    }

    /// Passes a native press to the button's regular action.
    @objc private func pressed(_ sender: NSButton) {
        guard let character = buttons.first(where: { $0.value === sender })?.key,
              let key = keys.first(where: { $0.character == character }) else { return }
        key.perform()
    }
}
