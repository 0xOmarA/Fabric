package import AppKit
package import FabricVoIP

/// The call's keypad: a phone's twelve keys, three to a row, each sending its telephone tone (DTMF) to the other side
/// (v1.19 `voip_events.md` "DTMF"), for the menus and PINs of a phone bridge or a conference service.
///
/// The call window opens it from the more menu's Show Keypad, which is offered only while the call's audio carries
/// tones (`CallWindowContent.offersKeypad`), and closes it when that stops (a hold, the end of the call). A key press or
/// the same character typed while the keypad is open sends one tone; nothing here waits for it, since WebRTC times the
/// tone. The tones are never shown back or logged: a tone sequence can be a PIN.
@MainActor
package final class CallKeypadController: NSViewController {
    /// What a key asks for.
    private let send: (DialTone) -> Void
    /// The keys, by tone.
    private var keys: [DialTone: NSButton] = [:]

    /// The side of a key.
    static let keySide: CGFloat = 52
    /// The space between keys and around the grid.
    static let spacing: CGFloat = 10

    /// A keypad whose keys ask `send` for their tone.
    package init(send: @escaping (DialTone) -> Void) {
        self.send = send
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The key of `tone`, once the view is loaded.
    package func key(for tone: DialTone) -> NSButton? {
        loadViewIfNeeded()
        return keys[tone]
    }

    /// The twelve keys, three to a row, in a group labelled Keypad that takes the keyboard.
    override package func loadView() {
        let root = KeypadView { [weak self] tone in self?.send(tone) }
        let rows = stride(from: 0, to: DialTone.keypad.count, by: 3).map { start in
            DialTone.keypad[start..<start + 3].map { tone in makeKey(tone) }
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = Self.spacing
        grid.columnSpacing = Self.spacing
        grid.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.spacing * 1.5),
            grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.spacing * 1.5),
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.spacing * 1.5),
            grid.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.spacing * 1.5),
        ])
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(CallStrings.keypad)
        root.setAccessibilityIdentifier("keypad")
        view = root
    }

    /// Takes the keyboard as the keypad opens, so typed digits, `*` and `#` send their tones.
    override package func viewDidAppear() {
        super.viewDidAppear()
        FormKit.window(of: view)?.makeFirstResponder(view)
    }

    /// One key: its character, large and in digits of one width, with an identifier a test finds whatever the language.
    private func makeKey(_ tone: DialTone) -> CallPressableButton {
        // A call control: the pointing hand over it, and the system bezel's own pressed look.
        let key = CallPressableButton(frame: .zero)
        key.title = String(tone.character)
        key.target = self
        key.action = #selector(keyPressed(_:))
        key.bezelStyle = .regularSquare
        key.font = CallType.keypadKey
        key.translatesAutoresizingMaskIntoConstraints = false
        key.widthAnchor.constraint(equalToConstant: Self.keySide).isActive = true
        key.heightAnchor.constraint(equalToConstant: Self.keySide).isActive = true
        key.setAccessibilityIdentifier("keypad." + String(tone.character))
        // A digit reads as itself; * and # are symbols, which VoiceOver and Voice Control need a word for (3.32.3).
        if let name = Self.name(of: tone) {
            key.setVoiceOverLabel(name)
            key.toolTip = name
        }
        keys[tone] = key
        return key
    }

    /// The word a key without a digit reads as: "Star" for *, "Pound" for #; nil for a digit.
    static func name(of tone: DialTone) -> String? {
        switch tone {
        case .star: CallStrings.keypadStar
        case .pound: CallStrings.keypadPound
        case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .zero: nil
        }
    }

    /// A key was pressed: its tone.
    @objc private func keyPressed(_ sender: NSButton) {
        guard let tone = keys.first(where: { $0.value === sender })?.key else {
            return
        }
        send(tone)
    }
}

/// The keypad's root: takes the keyboard while the keypad is open, so typing a digit, `*` or `#` sends its tone.
private final class KeypadView: NSView {
    /// What a typed key asks for.
    private let typed: (DialTone) -> Void

    /// A root sending typed tones to `typed`.
    init(typed: @escaping (DialTone) -> Void) {
        self.typed = typed
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The keypad takes the keyboard.
    override var acceptsFirstResponder: Bool { true }

    /// Each typed keypad character sends its tone; any other key goes on up the responder chain.
    override func keyDown(with event: NSEvent) {
        let tones = (event.charactersIgnoringModifiers ?? "").compactMap(DialTone.init(character:))
        guard !tones.isEmpty else {
            super.keyDown(with: event)
            return
        }
        tones.forEach(typed)
    }
}
