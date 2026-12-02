public import AppKit

/// The C60 status in the composing slot while the room requires another action: its caption beside its buttons, or,
/// for a refusal and wherever that column would be narrower than 260 pt, the caption across the bar and the buttons on
/// a row under it.
open class RoomStatusStrip: NSView {
    /// A native control and the size it needs for its resolved title.
    package struct Control {
        /// The button supplied by the room.
        package let button: NSButton
        /// Measures the title in the control's current state.
        package let size: () -> CGSize

        /// Retains the native action with the measurement it owns.
        package init(_ button: NSButton, size: @escaping () -> CGSize) {
            self.button = button
            self.size = size
        }
    }

    /// The C60 caption and control metrics in points.
    private enum Metrics {
        /// The leading and trailing margins.
        static let inset: CGFloat = 12
        /// The space between adjacent controls and between the caption and the first control.
        static let gap: CGFloat = 8
        /// The bar with no wrapping.
        static let singleLine: CGFloat = 44
        /// The bar with a wrapped caption.
        static let wrapped: CGFloat = 64
        /// An ordinary two-line caption is capped at this height.
        static let ordinaryCaption: CGFloat = 40
        /// Three lines of invitation wording at the minimum window width.
        static let invitationThreeLines: CGFloat = 54
        /// The height after which the caption needs its next line.
        static let lineThreshold: CGFloat = 20
        /// The initial width before the composer places the strip.
        static let initialWidth: CGFloat = 400
        /// The upper bound for the native attributed-string measurement.
        static let measureLimit: CGFloat = 1_000
        /// The narrowest caption column kept beside the buttons; a narrower one takes the bar's width with the buttons
        /// on a row under it (V2N-15, V1N-9: an inviter's address broke mid-word in a 125 to 250 pt column).
        static let narrowestBesideButtons: CGFloat = 260
    }

    /// The pending mark's symbol size and layout square.
    package static let pendingMarkSize: CGFloat = 16
    /// The outline triangle beside an invitation refusal.
    package static let refusalMarkSize: CGFloat = 13
    /// The size of the ordinary caption and the invitation's emphasized name.
    package static let captionFontSize: CGFloat = 14
    /// The size of the invitation's warning and first-contact notes.
    package static let invitationNoteFontSize: CGFloat = 13
    /// The warning symbol's configured point size.
    package static let invitationWarningSize: CGFloat = 12

    /// Styles the displayed invitation copy and keeps the warning beside its supplied symbol.
    package static func invitationCaption(
        _ caption: String, name: String?, identifier: String, warning: String?, firstContact: String?,
        fonts: (caption: NSFont, name: NSFont, note: NSFont), inks: (label: NSColor, secondary: NSColor),
        warningGlyph: NSImage?
    ) -> NSAttributedString {
        let text = NSMutableAttributedString(string: caption, attributes: [.font: fonts.caption, .foregroundColor: inks.label])
        let whole = caption as NSString
        if let name {
            let range = whole.range(of: name)
            if range.location != NSNotFound {
                text.addAttribute(.font, value: fonts.name, range: range)
            }
        }
        let id = whole.range(of: identifier, options: .backwards)
        if id.location != NSNotFound {
            text.addAttribute(.foregroundColor, value: inks.secondary, range: id)
        }
        if let warning {
            text.append(NSAttributedString(string: "\n"))
            let glyph = NSTextAttachment()
            glyph.image = warningGlyph
            text.append(NSAttributedString(attachment: glyph))
            text.append(NSAttributedString(string: " " + warning, attributes: [.font: fonts.note, .foregroundColor: inks.label]))
        }
        if let firstContact {
            text.append(NSAttributedString(string: "\n" + firstContact, attributes: [.font: fonts.note, .foregroundColor: inks.secondary]))
        }
        return text
    }

    /// The caption's visible and spoken text.
    package let caption = NSTextField(wrappingLabelWithString: "")
    /// The decorative clock or refusal triangle.
    package let statusMark = NSImageView()
    /// The controls in reading order.
    private var controls: [Control] = []
    /// The controls the current state can offer.
    private var visibleControls: [Control] = []
    /// The supplied styled caption, when the room includes an attribution or note.
    private var styledCaption: NSAttributedString?
    /// The full invitation guidance or refusal must remain readable.
    private var wrapsWholeCaption = false
    /// A refused choice keeps its full explanation above the remaining remedies.
    private var showsRefusal = false
    /// The native font at the strip's measured caption size.
    private let captionFont: NSFont

    /// The room supplies the caption's font and the correct ink for the glass.
    package init(font: NSFont, ink: NSColor) {
        captionFont = font
        super.init(frame: CGRect(x: 0, y: 0, width: Metrics.initialWidth, height: Metrics.singleLine))
        caption.font = font
        caption.textColor = ink
        caption.maximumNumberOfLines = 2
        caption.lineBreakMode = .byWordWrapping
        caption.cell?.truncatesLastVisibleLine = true
        setVoiceOverRole(.staticText)
        addSubview(caption)
        statusMark.isHidden = true
        statusMark.setAccessibilityElement(false)
        statusMark.cell?.setAccessibilityElement(false)
        addSubview(statusMark)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// A room assembles the strip using its native controls and resolved copy.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates shared with the composer.
    override public var isFlipped: Bool { true }

    /// Registers the actual native controls, in reading and key order.
    package func installControls(_ controls: [Control]) {
        self.controls = controls
        for control in controls {
            control.button.isHidden = true
            addSubview(control.button)
        }
    }

    /// Applies the room's current explanation and only the actions it can offer.
    package func showCaption(
        _ text: String, styled: NSAttributedString?, expands: Bool, actions: [NSButton], glyph: NSImage? = nil, actionsEnabled: Bool = true,
        refusal: Bool = false
    ) {
        statusMark.image = glyph
        statusMark.isHidden = glyph == nil
        styledCaption = styled
        wrapsWholeCaption = expands || refusal
        showsRefusal = refusal
        if let styled {
            caption.maximumNumberOfLines = 0
            caption.lineBreakMode = .byWordWrapping
            caption.attributedStringValue = styled
        } else {
            caption.maximumNumberOfLines = wrapsWholeCaption ? 0 : 2
            // A truncating break mode keeps a label to one line; wrapping with a truncated last line keeps both.
            caption.lineBreakMode = .byWordWrapping
            caption.cell?.truncatesLastVisibleLine = !wrapsWholeCaption
            caption.stringValue = text
        }
        caption.setAccessibilityLabel(text)
        caption.cell?.setAccessibilityLabel(text)
        setAccessibilityLabel(text)
        let available = Set(actions.map(ObjectIdentifier.init))
        for control in controls {
            control.button.isHidden = !available.contains(ObjectIdentifier(control.button))
            if !control.button.isHidden {
                control.button.isEnabled = actionsEnabled
            }
        }
        visibleControls = controls.filter { !$0.button.isHidden }
        caption.alignment = visibleControls.isEmpty && !refusal ? .center : .natural
        needsLayout = true
    }

    /// A standard caption fits 44 or 64 pt. An invitation grows to keep its sender and consequence visible.
    package func barHeight(forWidth width: CGFloat) -> CGFloat {
        let height = fittedCaptionHeight(width: captionWidth(in: width))
        if stacks(in: width) {
            let actions = visibleControls.isEmpty ? 0 : Metrics.gap + actionHeight
            return max(Metrics.wrapped, (height + actions + 2 * Metrics.inset).rounded(.up))
        }
        if height > Metrics.ordinaryCaption {
            return max(Metrics.wrapped, (height + 2 * Metrics.inset).rounded(.up))
        }
        return height > Metrics.lineThreshold ? Metrics.wrapped : Metrics.singleLine
    }

    /// Keeps the sentence centred vertically and the controls aligned to the trailing margin.
    override public func layout() {
        super.layout()
        let width = captionWidth(in: bounds.width)
        let height = fittedCaptionHeight(width: width)
        let stacked = stacks(in: bounds.width)
        let captionY = stacked ? Metrics.inset : (bounds.height - height) / 2
        let markCenter = stacked ? captionY + Metrics.lineThreshold / 2 : bounds.midY
        statusMark.frame = CGRect(x: Metrics.inset, y: markCenter - markSide / 2, width: markSide, height: markSide)
        caption.frame = CGRect(x: Metrics.inset + markWidth, y: captionY, width: width, height: height)
        let actionCenter = stacked ? bounds.height - Metrics.inset - actionHeight / 2 : bounds.midY
        var trailing = bounds.width - Metrics.inset
        for control in visibleControls.reversed() {
            let size = control.size()
            trailing -= size.width
            control.button.frame = CGRect(x: trailing, y: actionCenter - size.height / 2, width: size.width, height: size.height)
            trailing -= Metrics.gap
        }
    }

    /// The mark's measured square, determined by its feedback role.
    private var markSide: CGFloat { showsRefusal ? Self.refusalMarkSize : Self.pendingMarkSize }

    /// The caption begins after a visible mark and its gap.
    private var markWidth: CGFloat { statusMark.isHidden ? 0 : markSide + Metrics.gap }

    /// A stacked action row fits its tallest visible control.
    private var actionHeight: CGFloat { visibleControls.map { $0.size().height }.max() ?? 0 }

    /// Uses the native control and the backing cell for the caption's role.
    private func setVoiceOverRole(_ role: NSAccessibility.Role) {
        caption.setAccessibilityRole(role)
        caption.cell?.setAccessibilityRole(role)
    }

    /// Measures the caption against the region left by the available controls: the bar's width when it stacks.
    private func captionWidth(in width: CGFloat) -> CGFloat {
        stacks(in: width) ? max(width - 2 * Metrics.inset - markWidth, 1) : max(besideButtons(in: width), 1)
    }

    /// The caption column beside the visible controls in a bar `width` wide.
    private func besideButtons(in width: CGFloat) -> CGFloat {
        let buttonWidth = visibleControls.reduce(0) { $0 + $1.size().width }
        let gaps = CGFloat(visibleControls.count) * Metrics.gap
        return width - 2 * Metrics.inset - markWidth - buttonWidth - gaps
    }

    /// Whether the caption takes the bar's width with the controls on a row under it: a refusal always, and any caption
    /// whose column beside the controls would be narrower than `narrowestBesideButtons`.
    private func stacks(in width: CGFloat) -> Bool {
        showsRefusal || (!visibleControls.isEmpty && besideButtons(in: width) < Metrics.narrowestBesideButtons)
    }

    /// Reserves the full invitation text after measuring its available column.
    private func fittedCaptionHeight(width: CGFloat) -> CGFloat {
        let text = styledCaption ?? NSAttributedString(string: caption.stringValue, attributes: [.font: caption.font ?? captionFont])
        let size = CGSize(width: width, height: Metrics.measureLimit)
        let measured = text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
        if wrapsWholeCaption {
            let native = caption.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0
            return max(measured, native.rounded(.up))
        }
        if styledCaption != nil, measured > Metrics.ordinaryCaption {
            return max(measured, Metrics.invitationThreeLines)
        }
        return min(measured, Metrics.ordinaryCaption)
    }
}
