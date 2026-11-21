public import AppKit

/// The resolved colors and link decoration for an account reminder's current appearance.
package struct AccountReminderLook {
    /// The background of the band.
    package let fill: NSColor
    /// The sentence's ink.
    package let ink: NSColor
    /// Whether the link is underlined at rest.
    package let underlineLink: Bool

    /// The design values for the selected appearance.
    package init(fill: NSColor, ink: NSColor, underlineLink: Bool) {
        self.fill = fill
        self.ink = ink
        self.underlineLink = underlineLink
    }
}

/// The 48 pt account reminder along the window foot (DESIGN 3.20.2).
/// The caller supplies resolved text, existing controls and appearance values. The band owns their
/// geometry, whole-word truncation, VoiceOver reading order, display observation, and activation.
open class AccountReminderView: NSView {
    /// The measured band height (states/038).
    package static let bandHeight: CGFloat = 48
    /// The gaps between the glyph, sentence and action.
    private static let gap: CGFloat = 6
    /// The dismiss target's distance from the trailing edge.
    private static let closeCentre: CGFloat = 20
    /// The dismiss hit area's side.
    package static let dismissSide: CGFloat = 28
    /// The minimum gap between the action and dismiss hit areas.
    private static let actionClearance: CGFloat = 8
    /// Space reserved before the glyph when the sentence is abbreviated.
    private static let leadingInset: CGFloat = 16
    /// The window card radius in DESIGN 2.4.
    package static let cornerRadius: CGFloat = 6
    /// The sentence and link's Lato point size.
    package static let textSize: CGFloat = 15
    /// The bell and close glyph's point size.
    package static let glyphSize: CGFloat = 14

    /// The resolved full sentence, including when the visible copy is shorter.
    private let text: String
    /// The decorative bell or lock.
    package let bell = NSTextField(labelWithString: "")
    /// The visible sentence.
    package let sentenceLabel = NSTextField(labelWithString: "")
    /// The remedy's shared control instance.
    package let actionButton: NSButton
    /// The dismiss control instance.
    package let dismissButton: NSButton
    /// Queries the design colors and updates the supplied controls for the current appearance.
    private let look: (NSAppearance) -> AccountReminderLook
    /// Registers for display-option changes and returns the stop callback.
    private let observe: (@escaping () -> Void) -> (() -> Void)
    /// The current option registration while the band is mounted.
    private var stopObserving: (() -> Void)?
    /// The remedy callback.
    private let onLink: () -> Void
    /// The dismiss callback.
    private let onClose: () -> Void
    /// The link's resting decoration.
    package private(set) var usesUnderlinedAction = false

    /// Creates a foot band with already-resolved copy and the two permitted actions.
    package init(
        sentence text: String, glyph: String, font: NSFont, glyphFont: NSFont,
        actionButton: NSButton, dismissButton: NSButton,
        look: @escaping (NSAppearance) -> AccountReminderLook,
        observe: @escaping (@escaping () -> Void) -> (() -> Void) = { _ in {} },
        link: @escaping () -> Void, close: @escaping () -> Void
    ) {
        self.text = text
        self.actionButton = actionButton
        self.dismissButton = dismissButton
        self.look = look
        self.observe = observe
        self.onLink = link
        self.onClose = close
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: 0, height: Self.bandHeight)))
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        bell.stringValue = glyph
        bell.font = glyphFont
        bell.setAccessibilityElement(false)
        bell.cell?.setAccessibilityElement(false)
        sentenceLabel.font = font
        sentenceLabel.lineBreakMode = .byTruncatingTail
        sentenceLabel.stringValue = text
        sentenceLabel.setAccessibilityElement(false)
        sentenceLabel.cell?.setAccessibilityElement(false)
        actionButton.target = self
        actionButton.action = #selector(linkPressed)
        actionButton.identifier = NSUserInterfaceItemIdentifier("notificationsBanner.link")
        dismissButton.target = self
        dismissButton.action = #selector(closePressed)
        dismissButton.identifier = NSUserInterfaceItemIdentifier("notificationsBanner.close")
        [bell, sentenceLabel, actionButton, dismissButton].forEach(addSubview)
        identifier = NSUserInterfaceItemIdentifier("notificationsBanner")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
        paint()
    }

    /// The band is created only from resolved facts and actions.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Centres the bell, sentence and link in one line, leaving room for the trailing ✕.
    override public func layout() {
        super.layout()
        let height = bounds.height
        let closeX = bounds.width - Self.closeCentre - Self.dismissSide / 2
        dismissButton.frame = CGRect(x: closeX, y: ((height - Self.dismissSide) / 2).rounded(), width: Self.dismissSide, height: Self.dismissSide)
        let bellSize = bell.fittingSize
        let linkSize = actionButton.intrinsicContentSize
        let groupEnd = closeX - Self.actionClearance
        let fixed = bellSize.width + 2 * Self.gap + linkSize.width
        let room = max(0, groupEnd - Self.leadingInset - fixed)
        let shown = sentenceFitting(width: room)
        sentenceLabel.stringValue = shown
        sentenceLabel.toolTip = shown == text ? nil : text
        let sentenceSize = sentenceLabel.fittingSize
        let sentenceWidth = min(ceil(sentenceSize.width), room)
        let total = fixed + sentenceWidth
        var x = min(((bounds.width - total) / 2).rounded(), groupEnd - total)
        bell.frame = CGRect(x: x, y: ((height - bellSize.height) / 2).rounded(), width: bellSize.width, height: bellSize.height)
        x = bell.frame.maxX + Self.gap
        sentenceLabel.frame = CGRect(x: x, y: ((height - sentenceSize.height) / 2).rounded(), width: sentenceWidth, height: sentenceSize.height)
        x = sentenceLabel.frame.maxX + Self.gap
        actionButton.frame = CGRect(x: x, y: ((height - linkSize.height) / 2).rounded(), width: linkSize.width, height: linkSize.height)
    }

    /// The full sentence or its longest fitting prefix of whole words followed by an ellipsis.
    private func sentenceFitting(width: CGFloat) -> String {
        let full = text
        guard let measure = sentenceLabel.cell?.copy() as? NSCell else {
            return full
        }
        measure.stringValue = full
        guard ceil(measure.cellSize.width) > width else {
            return full
        }
        var shown = "…"
        full.enumerateSubstrings(in: full.startIndex..<full.endIndex, options: [.byWords, .localized, .substringNotRequired]) { _, word, _, stop in
            let candidate = String(full[..<word.upperBound]) + "…"
            measure.stringValue = candidate
            if ceil(measure.cellSize.width) <= width {
                shown = candidate
            } else {
                stop = true
            }
        }
        measure.stringValue = shown
        return ceil(measure.cellSize.width) <= width ? shown : ""
    }

    /// Follows option changes only while the band belongs to a window.
    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        stopObserving?()
        stopObserving = nil
        if newWindow != nil {
            stopObserving = observe { [weak self] in self?.paint() }
            paint()
        }
    }

    /// Redraws with the effective native appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Applies the resolved colors and invalidates the measured control frames.
    private func paint() {
        let style = look(effectiveAppearance)
        layer?.backgroundColor = style.fill.cgColor
        sentenceLabel.textColor = style.ink
        usesUnderlinedAction = style.underlineLink
        needsLayout = true
    }

    /// Performs the resolved remedy.
    @objc private func linkPressed() {
        onLink()
    }

    /// Asks the caller to dismiss the reminder.
    @objc private func closePressed() {
        onClose()
    }
}
