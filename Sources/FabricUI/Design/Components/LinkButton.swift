package import AppKit

/// The shared link-styled button (DESIGN 3.22.2, C41: links in `link`, underlined on hover; the lead's rules of
/// 2026-11-13; named apart from Room Settings' own `LinkButton`, which batch B22 owns): its
/// title in `link`, underlined while the pointer is over it where a click reaches it (`PointerHover`) and while it is
/// pressed, the pointing hand there (`PointerHand`, from `KeyStopButton`), and it may act on the first click when Fabric's
/// window is not the active one (`acceptsFirstMouse`). A press acts when the mouse comes up over it,
/// with no tracking loop. It joins the key-view loop as the window's other buttons do, and VoiceOver reads it as a link.
///
/// ```swift
/// let forgot = ContentLinkButton(title: "Forgot password?")
/// forgot.target = self
/// forgot.action = #selector(forgotPassword(_:))
/// let terms = ContentLinkButton(title: "Terms of Service", font: FabricFont.font(size: 12, weight: .regular, design: .standard))
/// ```
package final class ContentLinkButton: KeyStopButton, PointerHoverable {
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeAlways)
    /// The title's font.
    package let titleFont: NSFont
    /// The title's colour role: `link` unless a page gives another (a theme role on the list pane, C36).
    package let ink: PaintRole
    /// When the title is underlined: on hover (DESIGN 3.22.2) or always (Slack's sidebar and banner links, C36); a
    /// change re-applies the look, as a change of appearance does.
    package var underline: LinkUnderline {
        didSet { applyLook() }
    }
    /// The display options' contrast, which Fabric's own colours follow.
    package var contrast: ContrastSetting = .standard {
        didSet { applyLook() }
    }
    /// Whether the pointer is over the button where a click reaches it.
    package private(set) var isHovered = false {
        didSet { applyLook() }
    }
    /// Whether the mouse is down on the button.
    package private(set) var isPressed = false {
        didSet { applyLook() }
    }
    /// A symbol drawn after the title in the title's colour and counted in the link's size (a pull-down link's
    /// `chevron.down`), or nil.
    package let trailingSymbol: SymbolUse?
    /// Whether a click in an inactive window can also follow the link.
    private let takesFirstClick: Bool

    /// A disabled link neither underlines nor shows the hand (DESIGN 3.22.2: Create Account… while the page checks the
    /// server): turning it off drops its hover and press.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            applyLook()
        }
    }

    /// A link titled `title` in `font` (13 pt regular unless given), coloured `ink`, underlined as `underline` says.
    package init(
        title: String, font: NSFont = ContentLinkButton.standardFont, ink: PaintRole = .fixed(.link), underline: LinkUnderline = .onHover,
        trailingSymbol: SymbolUse? = nil, takesFirstClick: Bool = true
    ) {
        titleFont = font
        self.ink = ink
        self.underline = underline
        self.trailingSymbol = trailingSymbol
        self.takesFirstClick = takesFirstClick
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        setVoiceOverRole(.link)
        pointerHover.install(on: self)
        applyLook()
        setFrameSize(intrinsicContentSize)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The default link font: 13 pt regular.
    package static let standardFont = FabricFont.font(size: 13, weight: .regular, design: .standard)

    /// Whether the title is underlined now: always, or while hovered or pressed.
    package var isUnderlined: Bool {
        switch underline {
        case .always: true
        case .onHover: isHovered || isPressed
        }
    }

    /// Shows or drops the underline as the pointer hover changed; a disabled link takes no hover.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// Whether the link acts on the click that brings its window forward.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        takesFirstClick
    }

    /// The mouse went down on the link: it shows pressed until the mouse comes up.
    override package func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            return
        }
        isPressed = true
    }

    /// The mouse came up: the link acts when it is still over it.
    override package func mouseUp(with event: NSEvent) {
        guard isPressed else {
            return
        }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            performClick(nil)
        }
    }

    /// The title's width at its font, one line tall.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: attributedTitle.size().width.rounded(.up), height: attributedTitle.size().height.rounded(.up))
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The title follows a new text.
    override package var title: String {
        didSet {
            if !applyingLook {
                applyLook()
            }
        }
    }

    /// Whether the look is being applied, so the attributed title it sets never applies it again.
    private var applyingLook = false

    /// The title in `ink`, underlined while hovered or pressed.
    private func applyLook() {
        applyingLook = true
        defer { applyingLook = false }
        let colour = FabricColor.color(ink, contrast: contrast)
        var attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: colour]
        if isUnderlined && isEnabled {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        let shown = NSMutableAttributedString(string: title, attributes: attributes)
        if let trailingSymbol, let image = FabricSymbol.image(trailingSymbol, hierarchicalColour: colour) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: ((titleFont.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
            shown.append(NSAttributedString(string: "\u{2009}", attributes: [.font: titleFont]))
            shown.append(NSAttributedString(attachment: attachment))
        }
        attributedTitle = shown
        contentTintColor = colour
    }
}

/// When a link's title is underlined.
nonisolated package enum LinkUnderline: Sendable, Hashable, CaseIterable {
    /// While the pointer is over it where a click reaches it, and while it is pressed (DESIGN 3.22.2).
    case onHover
    /// At rest too: Slack's sidebar links and a banner's link on a dark band (C36).
    case always
}
