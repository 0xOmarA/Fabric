public import AppKit

/// Resolved colours of a status line, with an optional native drawing tone for its symbol.
package struct StatusLineLook {
    /// The progress track's colour.
    package let track: NSColor
    /// Completed progress.
    package let progress: NSColor
    /// A host-specific native appearance for the symbol and spinner.
    package let glyphAppearance: NSAppearance?
    /// A tint for a symbolic glyph. Waiting indicators follow AppKit.
    package let glyphTint: NSColor?
    /// The sentence's ink for the current backing surface and appearance.
    package let text: NSColor?

    /// The host resolves semantic colours against the surface's current appearance.
    package init(
        track: NSColor, progress: NSColor, glyphAppearance: NSAppearance? = nil, glyphTint: NSColor? = nil, text: NSColor? = nil
    ) {
        self.track = track
        self.progress = progress
        self.glyphAppearance = glyphAppearance
        self.glyphTint = glyphTint
        self.text = text
    }
}

/// The sidebar's C36 status row and overflow disclosure. Both the parent and the drawing use the same arrangement.
open class StatusLineView: NSView {
    /// The measured placements, each with its own action alignment.
    package enum Placement {
        /// Sentence with at most one remedy in the sidebar or detail card.
        case line
        /// Disclosure for hidden lines, aligned with the sidebar sentence.
        case overflow
        /// One line whose words are the remedy itself (the history sync's share, which opens its page): the button
        /// stands where the sentence starts and the sentence is not drawn, so the line never wraps onto a second.
        case link
    }

    /// The decorative shape to draw with the first line.
    package enum Glyph {
        /// Native indeterminate progress that respects reduced motion.
        case waiting
        /// A fixed-size symbol. An opaque tint preserves a warning against a vibrant surface.
        case symbol(NSImage, opaqueTint: Bool = false)
    }

    /// The single-line and progress pitches (DESIGN C36).
    package static let height = HealthLineMetrics.height
    /// The measured row pitch with a determinate bar.
    package static let progressHeight = HealthLineMetrics.progressHeight
    /// The dismiss hit area's side.
    package static let dismissSide = HealthLineMetrics.dismissSide
    /// The dismiss ✕ inside its hit target.
    package static let dismissMarkSize: CGFloat = 10
    /// The dismiss button: its hit target with C36's 4 pt plate corners.
    package static let dismissShape = IconButtonShape(side: dismissSide, radius: 4)
    /// The gap from a dismiss button to its line action.
    package static let dismissGap = HealthLineMetrics.dismissGap
    /// The accessibility action shared by dismissible lines.
    package static let dismissLabel = "Dismiss"

    /// The measured glyph at the start of the first line.
    package let glyph: NSView
    /// The wrapped or abbreviated sentence.
    package let label: NSTextField
    /// A remedy or overflow control supplied by the caller.
    package let button: NSButton?
    /// The close control retains its reserved hit area while its ink is hidden.
    private let dismissControl: NSButton?
    /// The determinate bar, when progress is known.
    package let bar: (track: NSView, fill: NSView)?
    /// The visible and accessible variant.
    private let placement: Placement
    /// The glyph and its tinting mode, retained for appearance changes.
    private let image: Glyph
    /// The already-resolved font used by the measure and label.
    private let font: NSFont
    /// The complete explanation may grow beyond the usual two-line limit.
    private let wrapsFullText: Bool
    /// Fraction of completed work, if the host has a measurement.
    private var progress: Double?
    /// Resolves native appearance and current colours.
    private let look: (NSAppearance) -> StatusLineLook
    /// The current reduced-motion value.
    private let reducesMotion: () -> Bool
    /// Observes changes to reduced motion only for a mounted waiting line.
    private let observeMotion: (@escaping (Bool) -> Void) -> (() -> Void)
    /// The current registration, if any.
    private var stopObserving: (() -> Void)?
    /// Where the supplied remedy or disclosure goes.
    private let onAction: () -> Void
    /// The state change the dismiss control requests.
    private let onDismiss: () -> Void
    /// The row has moved into a window and can anchor a card.
    package private(set) var isInWindow = false
    /// The pointer reaches the row.
    package private(set) var isHovered = false
    /// The dismiss control has keyboard focus.
    private var dismissFocused = false

    /// A measured line from resolved presentation inputs. Account state and operation handlers stay with the host.
    package init(
        text: String, accessibilityLabel: String? = nil, placement: Placement = .line, glyph image: Glyph,
        attributes: [NSAttributedString.Key: Any], font: NSFont, progress: Double? = nil, wrapsFullText: Bool = false,
        button: NSButton? = nil, dismissButton: NSButton? = nil,
        look: @escaping (NSAppearance) -> StatusLineLook,
        reducesMotion: @escaping () -> Bool = { false },
        observeMotion: @escaping (@escaping (Bool) -> Void) -> (() -> Void) = { _ in {} },
        action: @escaping () -> Void = {}, dismiss: @escaping () -> Void = {}
    ) {
        self.placement = placement
        self.image = image
        self.font = font
        self.wrapsFullText = wrapsFullText
        self.progress = progress
        self.button = button
        self.dismissControl = dismissButton
        self.look = look
        self.reducesMotion = reducesMotion
        self.observeMotion = observeMotion
        self.onAction = action
        self.onDismiss = dismiss
        glyph = Self.makeGlyph(image)
        label = Self.makeLabel(text, attributes: attributes, wrapsFullText: wrapsFullText)
        bar = progress.map { _ in (track: Self.barPart(), fill: Self.barPart()) }
        super.init(frame: CGRect(x: 0, y: 0, width: HealthLineMetrics.initialWidth, height: Self.height))
        addSubview(glyph)
        addSubview(label)
        if let button {
            if placement == .overflow {
                button.attributedTitle = NSAttributedString(string: text, attributes: attributes)
            }
            button.target = self
            button.action = #selector(activate)
            addSubview(button)
        }
        if let bar {
            addSubview(bar.track)
            addSubview(bar.fill)
        }
        if let dismissButton {
            dismissButton.target = self
            dismissButton.action = #selector(dismissLine)
            dismissButton.toolTip = Self.dismissLabel
            dismissButton.setAccessibilityLabel(Self.dismissLabel)
            dismissButton.cell?.setAccessibilityLabel(Self.dismissLabel)
            addSubview(dismissButton)
            showDismiss()
        }
        label.isHidden = placement != .line
        let spoken = accessibilityLabel ?? text
        label.toolTip = spoken
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spoken)
        paint()
        (glyph as? WaitingSpinner)?.setReducedMotion(reducesMotion())
    }

    /// Rows require resolved data.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The dismiss action is available to VoiceOver even while the close glyph is visually quiet.
    override public func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let dismissControl else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: Self.dismissLabel) { [weak dismissControl] in
                dismissControl?.performClick(nil)
                return true
            }
        ]
    }

    /// The window's pointer monitoring reports whether the row can receive a click.
    package func setHovered(_ hovered: Bool) {
        isHovered = hovered
        showDismiss()
    }

    /// The native control reports focus changes so the close remains visible during keyboard navigation.
    package func setDismissFocused(_ focused: Bool) {
        dismissFocused = focused
        showDismiss()
    }

    /// Whether the close glyph draws at the current pointer and focus state.
    package var showsDismiss: Bool {
        (dismissControl?.alphaValue ?? 0) > 0
    }

    /// The close ✕ shows at rest too, so a person sees the line can be closed (N28L-3); the pointer and keyboard focus
    /// light its plate.
    private func showDismiss() {
        dismissControl?.alphaValue = 1
    }

    /// The remedy or overflow disclosure the host supplied.
    @objc private func activate() {
        onAction()
    }

    /// Ask the host to apply its policy for the dismissed fact.
    @objc private func dismissLine() {
        onDismiss()
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// The height and frames share the same wrap and action placement decisions at the proposed width.
    package func rowHeight(forWidth width: CGFloat) -> CGFloat {
        geometry(forWidth: width).height
    }

    /// The row's height at its own width.
    package var rowHeight: CGFloat {
        rowHeight(forWidth: bounds.width)
    }

    /// The frames of a row, including the optional controls and the measured row height.
    private struct Geometry {
        /// The row's height in the footer or detail card.
        var height: CGFloat
        /// The symbol beside the first line.
        var glyph: CGRect
        /// The sentence.
        var label: CGRect
        /// The action or overflow disclosure.
        var button: CGRect = .zero
        /// The dismiss control, before the action.
        var dismiss: CGRect = .zero
        /// The full progress track.
        var track: CGRect = .zero
        /// The portion representing completed work.
        var fill: CGRect = .zero
    }

    /// Measures a sentence that wraps at the available text width.
    private func wrappedTextHeight(width: CGFloat) -> CGFloat {
        let measure = CGRect(origin: .zero, size: CGSize(width: width, height: HealthLineMetrics.textMeasureHeight))
        return label.cell?.cellSize(forBounds: measure).height.rounded(.up) ?? HealthLineMetrics.fallbackTextHeight
    }

    /// Measures one arrangement for the sentence, action, close and glyph, including the space the footer reserves.
    private func geometry(forWidth width: CGFloat) -> Geometry {
        let metrics = HealthLineMetrics.self
        let glyphSize = glyph is NSProgressIndicator ? CGSize(width: metrics.glyphSize, height: metrics.glyphSize) : glyph.fittingSize
        let glyphFrame = CGRect(
            x: (metrics.glyphCentre - glyphSize.width / 2).rounded(), y: ((Self.height - glyphSize.height) / 2).rounded(),
            width: glyphSize.width, height: glyphSize.height)
        // A close ✕ keeps the band's trailing corner for itself, on the line's first row, whatever else the line holds
        // (N28L-3: it sat before the action, which put it in the middle of a line whose action wrapped).
        let closeReserve = dismissControl == nil ? 0 : Self.dismissSide + Self.dismissGap
        let textWidth = max(width - metrics.textLeading - metrics.trailing - closeReserve, 0)
        let textHeight = font.boundingRectForFont.height.rounded(.up)
        let labelFrame = CGRect(x: metrics.textLeading, y: ((Self.height - textHeight) / 2).rounded(), width: textWidth, height: textHeight)
        var result = Geometry(height: bar == nil ? Self.height : Self.progressHeight, glyph: glyphFrame, label: labelFrame)

        if let button {
            let size = button.fittingSize
            let y = ((Self.height - size.height) / 2).rounded()
            if placement != .line {
                result.button = CGRect(x: metrics.textLeading, y: y, width: min(size.width, textWidth), height: size.height)
                return result
            }

            let natural = label.attributedStringValue.size().width.rounded(.up)
            let stacks = natural + metrics.inlineGap + size.width > textWidth
            if stacks {
                result.label.origin.y = metrics.wrappedInset
                result.label.size.height = wrappedTextHeight(width: textWidth)
                result.button = CGRect(
                    x: metrics.textLeading, y: result.label.maxY + metrics.stackedGap, width: min(size.width, textWidth), height: size.height)
                result.glyph.origin.y = firstLineGlyphY(label: result.label, glyph: glyphFrame, font: font)
                result.height = result.button.maxY + metrics.wrappedInset
            } else {
                result.button = CGRect(x: width - metrics.trailing - closeReserve - size.width, y: y, width: size.width, height: size.height)
                result.label.size.width = max(result.button.minX - metrics.inlineGap - metrics.textLeading, 0)
            }
            if dismissControl != nil {
                result.dismiss = trailingDismissFrame(width: width, glyph: result.glyph)
            }
            if stacks {
                return result
            }
        }

        if bar != nil, let progress {
            let y = labelFrame.maxY + metrics.progressGap
            result.track = CGRect(x: metrics.textLeading, y: y, width: textWidth, height: metrics.progressThickness)
            result.fill = CGRect(x: metrics.textLeading, y: y, width: (textWidth * CGFloat(progress)).rounded(), height: metrics.progressThickness)
        } else if button == nil, label.attributedStringValue.size().width.rounded(.up) + metrics.textCellPadding > textWidth {
            let twoLines = (2 * NSLayoutManager().defaultLineHeight(for: font)).rounded(.up)
            result.label.origin.y = metrics.wrappedInset
            let wrapped = wrappedTextHeight(width: textWidth)
            result.label.size.height = wrapsFullText ? wrapped : min(wrapped, twoLines)
            result.glyph.origin.y = firstLineGlyphY(label: result.label, glyph: glyphFrame, font: font)
            result.height = result.label.maxY + metrics.wrappedInset
        }
        if dismissControl != nil {
            result.dismiss = trailingDismissFrame(width: width, glyph: result.glyph)
        }
        return result
    }

    /// The close ✕'s frame: at the band's trailing edge, centred on the line's first row (its glyph's).
    private func trailingDismissFrame(width: CGFloat, glyph: CGRect) -> CGRect {
        CGRect(
            x: width - HealthLineMetrics.trailing - Self.dismissSide, y: (glyph.midY - Self.dismissSide / 2).rounded(),
            width: Self.dismissSide, height: Self.dismissSide)
    }

    /// Aligns the glyph with the first text line when a row wraps.
    private func firstLineGlyphY(label: CGRect, glyph: CGRect, font: NSFont) -> CGFloat {
        (label.minY + (font.ascender - font.capHeight / 2) - glyph.height / 2).rounded()
    }

    /// A label with the C36 wrapping and accessibility behaviour.
    private static func makeLabel(_ text: String, attributes: [NSAttributedString.Key: Any], wrapsFullText: Bool) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        var attributes = attributes
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        attributes[.paragraphStyle] = paragraph
        label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = wrapsFullText ? 0 : 2
        label.usesSingleLineMode = false
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = !wrapsFullText
        hideDecorative(label)
        return label
    }

    /// A native progress indicator or an image that keeps its tint on vibrant backgrounds.
    private static func makeGlyph(_ glyph: Glyph) -> NSView {
        switch glyph {
        case .waiting:
            let spinner = WaitingSpinner()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.isDisplayedWhenStopped = true
            hideDecorative(spinner)
            return spinner
        case .symbol(let image, _):
            let view = SolidGlyphView(image: image)
            view.imageScaling = .scaleNone
            hideDecorative(view)
            return view
        }
    }

    /// Decorations repeat the line's spoken sentence.
    private static func hideDecorative(_ view: NSView) {
        view.setAccessibilityElement(false)
        (view as? NSControl)?.cell?.setAccessibilityElement(false)
    }

    /// The track and completed portion share the measured corner treatment.
    private static func barPart() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = HealthLineMetrics.progressRadius
        return view
    }

    /// Places the same arrangement the footer measured.
    override public func layout() {
        super.layout()
        let frames = geometry(forWidth: bounds.width)
        glyph.frame = frames.glyph
        label.frame = frames.label
        button?.frame = frames.button
        dismissControl?.frame = frames.dismiss
        bar?.track.frame = frames.track
        bar?.fill.frame = frames.fill
        paint()
    }

    /// Updates a determinate row in place, keeping its mounted view and announced status.
    package func updateProgress(_ fraction: Double, text: String) {
        guard bar != nil else {
            return
        }
        progress = fraction
        if label.stringValue != text {
            label.attributedStringValue = Self.replacingText(of: label.attributedStringValue, with: text)
            label.toolTip = text
            setAccessibilityLabel(text)
        }
        needsLayout = true
    }

    /// Changes the row's words and its button's title in place, keeping its view, its button and the element
    /// Accessibility reads, so a line whose words follow a count (the history sync's share) never leaves the tree.
    package func updateWords(text: String, buttonTitle: String?) {
        if label.stringValue != text {
            label.attributedStringValue = Self.replacingText(of: label.attributedStringValue, with: text)
            label.toolTip = text
            setAccessibilityLabel(text)
        }
        if let buttonTitle, let button, button.title != buttonTitle {
            button.title = buttonTitle
        }
        needsLayout = true
    }

    /// Updates the disclosure's count without replacing its keyboard target.
    package func updateOverflow(text: String, spoken: String) {
        guard placement == .overflow, let button, button.title != text else {
            return
        }
        let title = Self.replacingText(of: button.attributedTitle, with: text)
        button.title = text
        button.attributedTitle = title
        label.toolTip = spoken
        setAccessibilityLabel(spoken)
        needsLayout = true
    }

    /// Replaces visible words while keeping the existing text attributes.
    private static func replacingText(of original: NSAttributedString, with replacement: String) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: original)
        copy.replaceCharacters(in: NSRange(location: 0, length: copy.length), with: replacement)
        return copy
    }

    /// The bar's width share (tests).
    package var barFillWidth: CGFloat? {
        bar?.fill.frame.width
    }

    /// The bar's track width (tests).
    package var barTrackWidth: CGFloat? {
        bar?.track.frame.width
    }

    /// Wait indicators subscribe to motion changes only while in a window.
    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        isInWindow = newWindow != nil
        stopObserving?()
        stopObserving = nil
        guard newWindow != nil, let spinner = glyph as? WaitingSpinner else {
            return
        }
        spinner.setReducedMotion(reducesMotion())
        stopObserving = observeMotion { [weak spinner] reduced in
            spinner?.setReducedMotion(reduced)
        }
    }

    /// Resolve the current native tint and progress colours when appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Applies the surface's native appearance and semantic colours.
    private func paint() {
        let style = look(effectiveAppearance)
        let words = label.attributedStringValue
        let currentInk = (try? AttributedString(words, including: \.appKit))?.runs.first?.appKit.foregroundColor
        if let ink = style.text, words.length > 0, currentInk != ink {
            let recoloured = NSMutableAttributedString(attributedString: words)
            recoloured.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: recoloured.length))
            label.attributedStringValue = recoloured
        }
        bar?.track.layer?.backgroundColor = style.track.cgColor
        bar?.fill.layer?.backgroundColor = style.progress.cgColor
        glyph.appearance = style.glyphAppearance
        if let tint = style.glyphTint, let view = glyph as? NSImageView, case .symbol(let symbol, let opaqueTint) = image {
            if opaqueTint {
                view.image = Self.painted(symbol, tint)
            } else {
                view.contentTintColor = tint
            }
        }
    }

    /// Draws an opaque warning symbol so vibrancy preserves its colour.
    private static func painted(_ symbol: NSImage, _ colour: NSColor) -> NSImage {
        let image = NSImage(size: symbol.size, flipped: false) { @Sendable rect in
            symbol.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// A line's glyph that draws in its own tint: the pane's glass would otherwise draw a template symbol vibrant, which
/// greys the tier-2 warning colour.
private final class SolidGlyphView: NSImageView {
    /// No vibrancy.
    override var allowsVibrancy: Bool {
        false
    }
}

/// A waiting line's spinner, which says whether it spins (AppKit does not). It is the health area's one looping
/// animation, so under Reduce Motion it rests on its static frame (DESIGN.md 3.20.7).
package final class WaitingSpinner: NSProgressIndicator {
    /// Whether `startAnimation` ran last.
    package private(set) var isSpinning = false

    /// Spins under standard motion; rests on its static frame (`isDisplayedWhenStopped`) under Reduce Motion.
    func setReducedMotion(_ reduced: Bool) {
        if reduced && isSpinning {
            stopAnimation(nil)
        } else if !reduced && !isSpinning {
            startAnimation(nil)
        }
    }

    /// Starts spinning.
    override package func startAnimation(_ sender: Any?) {
        super.startAnimation(sender)
        isSpinning = true
    }

    /// Stops spinning.
    override package func stopAnimation(_ sender: Any?) {
        super.stopAnimation(sender)
        isSpinning = false
    }
}
