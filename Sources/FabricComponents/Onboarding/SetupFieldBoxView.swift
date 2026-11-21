public import AppKit

/// A passive line after a native input, with the same cell inset and fitting policy.
@MainActor
package protocol SetupEditorSuffix: NSTextField {
    /// The native glyphs' inset from the label's leading edge.
    var textInset: CGFloat { get }
    /// The width before clipping to part of the field.
    var fittingWidth: CGFloat { get }
}

/// A text field in Slack's bordered box (DESIGN 3.22.2; `states/002` at 2x, `states/030` for a refusal): 46 pt with the
/// look of `SetupEditorChrome`. The view is the box with the halo's 4 pt around it (`outset`), so the halo is drawn inside
/// its bounds. The field itself is the page view's borderless `SetupTextInput` or `SetupSecureInput`, inset 12 pt from
/// each side of the box, as tall as the field editor's line, the line its insertion point spans, and placed so the box's
/// centre is midway between that line's centre and its capitals' centre, or on the line's centre for a secure field's
/// bullets (`SetupEditorLine.centre(of:secure:)`): those fields draw
/// their resting text and placeholder on the line the field editor draws while editing, so the text and the insertion
/// point sit where Slack's do (`states/002` at 2x: the capitals' top 16.5 pt below the top edge, the baseline 16.0 pt
/// above the bottom edge) at rest and while editing alike. Typed text survives a page change. A suffix (Create Account's ":example.org")
/// is drawn in Bold `nameText` straight after what the field holds, or after its placeholder while it is empty, in the
/// same line, so it moves as the user types, as Slack's ".slack.com" does (`states/004`); a text too long for the box
/// scrolls under the field and the suffix stays at the box's trailing end. The suffix takes at most half the box's text
/// room, cut in its middle beyond that, so a long server name never crowds out what the user types or runs past the
/// box. On an onboarding step the box takes Slack's step radius, 8 pt (gallery `02-desktop-onboarding/05`).
open class SetupFieldBoxView: NSView {
    /// The box's visible height.
    package static let height = SetupEditorMetrics.height
    /// The box's corner on the sign-in page.
    package static let radius = SetupEditorMetrics.radius
    /// The box's corner on an onboarding step.
    package static let stepRadius = SetupEditorMetrics.stepRadius
    /// The leading and trailing text inset.
    package static let textInset = SetupEditorMetrics.inset
    /// The area outside the visible face for its halo.
    package static let outset = SetupEditorMetrics.halo
    /// The field inside.
    package let field: NSTextField
    /// How the box is drawn now.
    package var editorLook: SetupEditorLook = .rest {
        didSet {
            if editorLook != oldValue {
                applyLook()
            }
        }
    }
    /// Resolves the current roles at each layout, state or appearance change.
    private let colours: (SetupEditorLook, NSAppearance) -> SetupEditorPalette
    /// The typography of a field before the host supplies the content's font.
    private let fallbackFont: NSFont
    /// Shapes suffix text in the same font family as the native field.
    private let suffixContents: (String) -> NSAttributedString
    /// Creates the field's passive single-line suffix label.
    private let labelForSuffix: (NSAttributedString) -> any SetupEditorSuffix
    /// The corner radius drawn: `radius` on a sign-in page, `stepRadius` on an onboarding step.
    package var cornerRadius: CGFloat = SetupEditorMetrics.radius {
        didSet {
            if cornerRadius != oldValue {
                applyLook()
            }
        }
    }
    /// The text drawn after the field's text, when the field has one.
    package var suffix: String? {
        didSet {
            if suffix != oldValue {
                showSuffix()
            }
        }
    }
    /// The suffix's label, while there is a suffix.
    package private(set) var editorSuffixLabel: (any SetupEditorSuffix)?
    /// The fill, edge and halo.
    private let layers = SetupEditorChrome()

    /// A measured box around an AppKit field without changing its editing or storage policy.
    package init(
        field: NSTextField, chrome: SetupEditorChrome, fallbackFont: NSFont,
        suffixContents: @escaping (String) -> NSAttributedString,
        labelForSuffix: @escaping (NSAttributedString) -> any SetupEditorSuffix,
        colours: @escaping (SetupEditorLook, NSAppearance) -> SetupEditorPalette
    ) {
        self.field = field
        self.fallbackFont = fallbackFont
        self.suffixContents = suffixContents
        self.labelForSuffix = labelForSuffix
        self.colours = colours
        layers = chrome
        let haloRoom = 2 * Self.outset
        super.init(frame: NSRect(x: 0, y: 0, width: SetupPageMetrics.columnWidth + haloRoom, height: Self.height + haloRoom))
        wantsLayer = true
        layers.install(in: layer)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        addSubview(field)
        applyLook()
    }

    /// Boxes are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-down coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// The box's rectangle in the view, inside the halo's room.
    package var boxRect: CGRect {
        bounds.insetBy(dx: Self.outset, dy: Self.outset)
    }

    /// The text cursor over the whole box, not only over the field's line, as a click anywhere in it edits the field.
    override public func resetCursorRects() {
        addCursorRect(boxRect, cursor: .iBeam)
    }

    /// A click in the box around the field's line puts the focus in the field.
    override public func mouseDown(with event: NSEvent) {
        guard field.isEnabled, boxRect.contains(convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        clickWindow?.makeFirstResponder(field)
    }

    /// The window the box is in, as AppKit hands it over (`viewWillMove(toWindow:)`), for a click's focus.
    private weak var clickWindow: NSWindow?

    /// Keeps the window the box is joining.
    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        clickWindow = newWindow
    }

    /// The box's frame in the superview: the view's frame less the halo's room.
    package var boxFrame: CGRect {
        frame.insetBy(dx: Self.outset, dy: Self.outset)
    }

    /// The colour the edge is stroked in now.
    package var edgeColour: CGColor? {
        layers.edgeColour
    }

    /// The colour of the halo around the box now; nil while the box has none.
    package var haloColour: CGColor? {
        layers.haloColour
    }

    /// The corner radius the box's fill is drawn with now.
    package var plateRadius: CGFloat {
        layers.plate.cornerRadius
    }

    /// Centres the field's line in the box, keeping the suffix's width free at its trailing end, and puts the suffix
    /// straight after the field's text or placeholder.
    override public func layout() {
        super.layout()
        let box = boxRect
        let font = field.font ?? fallbackFont
        let height = SetupEditorLine.height(of: font)
        let room = max(0, box.width - 2 * Self.textInset)
        let suffixWidth = min(editorSuffixLabel?.fittingWidth ?? 0, (room * SetupEditorMetrics.suffixShare).rounded(.down))
        field.frame = CGRect(
            x: box.minX + Self.textInset, y: SetupEditorLine.halfPoint(box.midY - SetupEditorLine.centre(of: font, secure: field is NSSecureTextField)),
            width: room - suffixWidth, height: height)
        if let editorSuffixLabel {
            let ink = field.frame.minX + Self.fieldTextInset(field) + min(shownTextWidth, field.frame.width - 2 * Self.fieldTextInset(field))
            editorSuffixLabel.frame = CGRect(x: (ink - editorSuffixLabel.textInset).rounded(), y: field.frame.minY, width: suffixWidth, height: height)
        }
        applyLook()
    }

    /// The width of what the field shows on its line: its text, or its placeholder while it is empty.
    private var shownTextWidth: CGFloat {
        let text = field.stringValue
        if text.isEmpty {
            return field.placeholderAttributedString?.size().width ?? 0
        }
        return NSAttributedString(string: text, attributes: [.font: field.font ?? fallbackFont]).size().width
    }

    /// How far a field's text starts in from its leading edge: the cell's inset and the text container's 2 pt line
    /// fragment padding, as a label's.
    package static func fieldTextInset(_ field: NSTextField) -> CGFloat {
        SetupEditorLine.textInset(of: field)
    }

    /// Makes, updates or removes the suffix's label: a single line drawn on the field's own line (`SetupLineLabel`),
    /// cut in its middle where the box gives it less than its width.
    private func showSuffix() {
        guard let suffix else {
            editorSuffixLabel?.removeFromSuperview()
            editorSuffixLabel = nil
            needsLayout = true
            return
        }
        let text = NSMutableAttributedString(attributedString: suffixContents(suffix))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingMiddle
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        if let editorSuffixLabel {
            editorSuffixLabel.attributedStringValue = text
        } else {
            let label = labelForSuffix(text)
            label.lineBreakMode = .byTruncatingMiddle
            addSubview(label)
            editorSuffixLabel = label
        }
        needsLayout = true
    }

    /// Re-resolves the colours.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The fill, the edge and the halo in the current appearance.
    package func applyLook() {
        guard layer != nil else {
            return
        }
        layers.show(box: boxRect, radius: cornerRadius, bounds: bounds, palette: colours(editorLook, effectiveAppearance))
    }
}
