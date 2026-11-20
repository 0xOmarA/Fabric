public import AppKit

/// The native C41 link action. Hosts supply title and palette and can attach window-level pointer tracking.
/// The button owns the underline, inline symbol, click cancellation and link accessibility role.
open class LinkButtonView: ActionButtonView {
    /// The title measurement, also used to align an optional trailing symbol to its caps.
    public let titleFont: NSFont
    /// Whether a click reaches the link at the current pointer location.
    public private(set) var isHovered = false
    /// Whether the current pointer press began on the link.
    public private(set) var isPressed = false
    /// The C36 variant underlines an enabled link even with no pointer interaction.
    package var showsUnderlineAtRest: Bool {
        didSet { applyLook() }
    }
    /// The palette for the current appearance and display options.
    private var ink: @MainActor () -> NSColor
    /// Creates the accompanying glyph in the title's current colour.
    private let trailingImage: (@MainActor (NSColor) -> NSImage?)?
    /// Assigning the native attributed title may update the plain title.
    private var applyingLook = false

    /// A link that affects this window, with a measured title and an optional trailing menu indication.
    package init(
        title: String, font: NSFont, showsUnderlineAtRest: Bool,
        ink: @escaping @MainActor () -> NSColor, trailingImage: (@MainActor (NSColor) -> NSImage?)? = nil
    ) {
        titleFont = font
        self.showsUnderlineAtRest = showsUnderlineAtRest
        self.ink = ink
        self.trailingImage = trailingImage
        super.init(frame: .zero)
        reach = .local
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        setAccessibilityRole(.link)
        cell?.setAccessibilityRole(.link)
        self.title = title
        setFrameSize(intrinsicContentSize)
    }

    /// Links are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The underline policy, before removing the decoration from an unavailable action.
    public var isUnderlined: Bool {
        showsUnderlineAtRest || isHovered || isPressed
    }

    /// Refreshes colours when the host changes contrast or theme.
    package func setLinkInk(_ ink: @escaping @MainActor () -> NSColor) {
        self.ink = ink
        applyLook()
    }

    /// Projects reach-tested pointer movement into the link's visible state.
    package func setLinkHovered(_ hovered: Bool) {
        let reached = hovered && isEnabled
        guard reached != isHovered else {
            return
        }
        isHovered = reached
        applyLook()
    }

    /// An unavailable link clears a press in flight and drops the hover underline.
    override open var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            applyLook()
        }
    }

    /// A pointer press starts at the link and avoids the native tracking loop.
    override open func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            return
        }
        isPressed = true
        applyLook()
    }

    /// The press acts on release within the title's native hit area.
    override open func mouseUp(with event: NSEvent) {
        guard isPressed else {
            return
        }
        isPressed = false
        applyLook()
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            performClick(nil)
        }
    }

    /// Native keyboard and accessibility actions continue to use AppKit's title and target.
    override open var title: String {
        didSet {
            if !applyingLook {
                applyLook()
            }
        }
    }

    /// Width and height of the title and optional glyph in the same run that AppKit draws.
    override open var intrinsicContentSize: NSSize {
        NSSize(width: attributedTitle.size().width.rounded(.up), height: attributedTitle.size().height.rounded(.up))
    }

    /// The title and its symbol resolve in the same new appearance.
    override open func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Updates the native title with one line of text, decorated only while the action is available.
    private func applyLook() {
        applyingLook = true
        defer { applyingLook = false }
        let colour = ink()
        var attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: colour]
        if isUnderlined && isEnabled {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        let line = NSMutableAttributedString(string: title, attributes: attributes)
        if let image = trailingImage?(colour) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(
                x: 0, y: ((titleFont.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
            line.append(NSAttributedString(string: "\u{2009}", attributes: [.font: titleFont]))
            line.append(NSAttributedString(attachment: attachment))
        }
        attributedTitle = line
        contentTintColor = colour
    }
}
