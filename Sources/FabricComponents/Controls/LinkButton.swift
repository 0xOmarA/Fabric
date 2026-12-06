package import AppKit

/// The native C41 link state and title. A button forwards its native events and keeps its existing key-loop host.
@MainActor
package final class LinkButtonPresentation {
    /// The line-space contract of the link's surface.
    package enum Role {
        /// The ordinary link uses the title's native height.
        case content
        /// Room Settings leaves the text unadorned and shows hover on its row.
        case roomSettings
        /// C36 reserves a 16 pt title target inside the status line.
        case status

        /// The reserved height before accounting for the native title.
        fileprivate var minimumHeight: CGFloat {
            switch self {
            case .content, .roomSettings: 0
            case .status: 16
            }
        }
    }

    /// The inline Edit and Copy action's font size.
    package static let settingsEditSize: CGFloat = 13
    /// The primary action's font size in a room settings row.
    package static let settingsActionSize: CGFloat = 15

    /// The line-space contract of the mounted link.
    private let role: Role
    /// The title measurement, also used to align a trailing symbol to its caps.
    package let titleFont: NSFont
    /// Whether a click reaches the link at the current pointer location.
    package private(set) var isHovered = false
    /// Whether the current pointer press began on the link.
    package private(set) var isPressed = false
    /// The C36 variant underlines an enabled link even at rest.
    private var showsUnderlineAtRest: Bool
    /// The palette for the current appearance and display options.
    private var ink: @MainActor () -> NSColor
    /// Creates the accompanying glyph in the title's current colour.
    private let trailingImage: (@MainActor (NSColor) -> NSImage?)?
    /// Assigning an attributed title may update the enclosing button's plain title.
    private var applyingLook = false
    /// A Room Settings link underlined while hovered, as Slack's Edit.
    package var underlinesOnHover = false

    /// The measured title, underline variant and optional trailing menu indication.
    package init(
        font: NSFont, showsUnderlineAtRest: Bool, role: Role = .content,
        ink: @escaping @MainActor () -> NSColor, trailingImage: (@MainActor (NSColor) -> NSImage?)? = nil
    ) {
        titleFont = font
        self.role = role
        self.showsUnderlineAtRest = showsUnderlineAtRest
        self.ink = ink
        self.trailingImage = trailingImage
    }

    /// Sets up an accessible native link with the action's current first-click policy.
    package func install(on button: NSButton, title: String, reach: ActionButtonReach = .local) {
        (button as? ActionButtonView)?.reach = reach
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.title = title
        if role == .roomSettings {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setAccessibilityLabel(title)
            button.cell?.setAccessibilityLabel(title)
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        } else {
            button.setButtonType(.momentaryChange)
            button.setAccessibilityRole(.link)
            button.cell?.setAccessibilityRole(.link)
        }
        refresh(button)
        if role != .roomSettings {
            button.setFrameSize(intrinsicSize(for: button))
        }
    }

    /// The underline policy before removing the decoration from an unavailable action.
    package var isUnderlined: Bool {
        (role != .roomSettings || underlinesOnHover) && (showsUnderlineAtRest || isHovered || isPressed)
    }

    /// Updates the link's role when its host changes contrast or theme.
    package func setInk(_ ink: @escaping @MainActor () -> NSColor, on button: NSButton) {
        self.ink = ink
        refresh(button)
    }

    /// Updates the rest underline without dropping the current pointer state.
    package func setUnderlinedAtRest(_ always: Bool, on button: NSButton) {
        showsUnderlineAtRest = always
        refresh(button)
    }

    /// Projects reach-tested pointer movement into the native title.
    package func setHovered(_ hovered: Bool, on button: NSButton) {
        let reached = hovered && button.isEnabled
        guard reached != isHovered else {
            return
        }
        isHovered = reached
        refresh(button)
    }

    /// An unavailable action clears a press in flight and drops the hover underline.
    package func updateAvailability(on button: NSButton) {
        if !button.isEnabled {
            isHovered = false
            isPressed = false
        }
        refresh(button)
    }

    /// Mirrors the native button's highlighted tracking state without dispatching its action.
    package func setNativePress(_ pressed: Bool, on button: NSButton) {
        let active = pressed && button.isEnabled
        guard active != isPressed else { return }
        isPressed = active
        refresh(button)
    }

    /// Begins a pointer press without entering the native button's tracking loop.
    package func beginPress(on button: NSButton) {
        guard button.isEnabled else {
            return
        }
        isPressed = true
        refresh(button)
    }

    /// Releases a press inside the native click area and calls the same target as Space or VoiceOver.
    package func releasePress(on button: NSButton, at location: CGPoint) {
        guard isPressed else {
            return
        }
        isPressed = false
        refresh(button)
        if button.bounds.contains(button.convert(location, from: nil)) {
            button.performClick(nil)
        }
    }

    /// Measures the native line and symbol as one title.
    package func intrinsicSize(for button: NSButton) -> CGSize {
        let size = button.attributedTitle.size()
        return CGSize(width: size.width.rounded(.up), height: max(size.height.rounded(.up), role.minimumHeight))
    }

    /// Styles a transcript's native link while its row owns the target and click policy.
    package static func setTitle(
        _ title: String, on button: NSButton, font: NSFont, ink: NSColor, alignment: NSTextAlignment = .natural
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
    }

    /// The thin space and the attachment character a trailing image adds after the words.
    static let chevronJoin = "\u{2009}\u{FFFC}"

    /// Resolves title and image roles in the current appearance and updates the native title.
    package func refresh(_ button: NSButton) {
        guard !applyingLook else {
            return
        }
        applyingLook = true
        defer { applyingLook = false }
        let colour = ink()
        var attributes: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: colour]
        if isUnderlined && button.isEnabled {
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        // The native title holds the last refresh's thin space and chevron (U+FFFC); the words are built again without
        // them, or each refresh would add one more chevron and push the words off centre (V2N-27).
        let words = trailingImage == nil ? button.title : button.title.replacingOccurrences(of: Self.chevronJoin, with: "")
        let line = NSMutableAttributedString(string: words, attributes: attributes)
        if let image = trailingImage?(colour) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(
                x: 0, y: ((titleFont.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
            line.append(NSAttributedString(string: Self.chevronJoin.prefix(1).description, attributes: [.font: titleFont]))
            line.append(NSAttributedString(attachment: attachment))
        }
        button.attributedTitle = line
        button.contentTintColor = colour
    }
}
