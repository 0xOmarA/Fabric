public import AppKit

/// The native choice values in DESIGN C69.
nonisolated package enum ChoiceMarkKind: Sendable, Hashable {
    /// A checkbox.
    case checkbox
    /// A radio.
    case radio
}

/// The choice marks measured in DESIGN C69 and §3.13.2. Each variant keeps the geometry and roles of its placement.
nonisolated package enum ChoiceMarkVariant: Sendable, Hashable {
    /// The 13 pt square and 13 pt radio used in Settings and Preferences sheets.
    case preferences(ChoiceMarkKind)
    /// The 14 pt square used in room details, room settings and confirmations.
    case details
    /// The 13 pt in-flow sign-in choice (DESIGN 3.22.8).
    case setup

    /// The role and native selection behaviour.
    var kind: ChoiceMarkKind {
        switch self {
        case .preferences(let kind): kind
        case .details, .setup: .checkbox
        }
    }

    /// The width and height of the mark.
    package var side: CGFloat {
        switch self {
        case .preferences, .setup: 13
        case .details: 14
        }
    }

    /// The checkbox corner radius. Radios use the entire circle.
    package var radius: CGFloat {
        switch self {
        case .preferences, .setup: 2
        case .details: 3
        }
    }

    /// The three points and stroke width of the checked mark, in top-down point coordinates.
    var check: (start: CGPoint, bend: CGPoint, end: CGPoint, width: CGFloat) {
        switch self {
        case .preferences: (CGPoint(x: 2.6, y: 6.5), CGPoint(x: 5.2, y: 9.1), CGPoint(x: 10.4, y: 2.6), 2.08)
        case .details: (CGPoint(x: 3.4, y: 7.2), CGPoint(x: 6, y: 9.8), CGPoint(x: 10.8, y: 4.4), 2)
        case .setup: (CGPoint(x: 3, y: 6.8), CGPoint(x: 5.4, y: 9.2), CGPoint(x: 10, y: 4), 1.8)
        }
    }

    /// Whether the tick has round ends; the web control's (Preferences) is cut square.
    var roundTick: Bool {
        if case .preferences = self { false } else { true }
    }
}

/// The label offsets beside the checkbox in room Details and Room Settings (DESIGN 3.13.2).
nonisolated package enum DetailsChoiceMetrics {
    /// The label slot from the mark's leading edge to the start of the sentence field.
    package static let sentenceIndent: CGFloat = 25
}

/// The design roles already resolved to the colours used by one mark.
@MainActor
package struct ChoiceMarkPalette {
    /// The selected fill and radio dot.
    package let on: NSColor
    /// The background while off.
    package let off: NSColor
    /// The outline while off.
    package let edge: NSColor
    /// The check or inside of the selected radio.
    package let ink: NSColor

    /// The held Details overlay resolved using the same roles as an outlined action.
    let pressedOverlay: (NSAppearance) -> NSColor?

    /// The colours of the measured mark in its host's contrast.
    package init(on: NSColor, off: NSColor, edge: NSColor, ink: NSColor, pressedOverlay: @escaping (NSAppearance) -> NSColor? = { _ in nil }) {
        self.on = on
        self.off = off
        self.edge = edge
        self.ink = ink
        self.pressedOverlay = pressedOverlay
    }
}

/// A native choice button with a measured checkbox or radio mark. Supply the committed value and the permitted
/// target/action; AppKit changes the value and sends the action. The label is read on the button itself.
open class ChoiceMarkView: NSButton {
    /// The appearance and interaction rules of the placement.
    package let variant: ChoiceMarkVariant
    /// The host's colours in its current contrast, dynamic across appearance changes.
    private var palette: ChoiceMarkPalette
    /// The current label the host supplies for the choice.
    private var choiceLabel: String
    /// The press shade applied to the selected fill or unchecked well.
    private static let pressShade: CGFloat = 0.1

    /// The native cell relays a held press before the choice value changes.
    override public class var cellClass: AnyClass? {
        get { NativeHeldButtonCell.self }
        set {}
    }

    /// Whether the checkbox shows the mixed state (`showMixed`): its value is not known, so it is neither checked nor
    /// unchecked.
    package private(set) var isMixed = false

    /// Whether the choice is checked or selected.
    package var isChecked: Bool {
        get { state == .on }
        set {
            state = newValue ? .on : .off
            needsDisplay = true
        }
    }

    /// Builds a choice; the host supplies the label and the current value.
    package init(variant: ChoiceMarkVariant, isOn: Bool, label: String, palette: ChoiceMarkPalette) {
        self.variant = variant
        self.palette = palette
        choiceLabel = label
        super.init(frame: NSRect(x: 0, y: 0, width: variant.side, height: variant.side))
        setButtonType(variant.kind == .checkbox ? .switch : .radio)
        title = ""
        isBordered = false
        focusRingType = .exterior
        imagePosition = variant == .details ? .noImage : .imageOnly
        if variant == .preferences(.checkbox), let cell = cell as? NativeHeldButtonCell {
            cell.highlightsBy = []
            cell.heldDidChange = { [weak self] held in self?.showPreferencesPress(held) }
        }
        show(isOn: isOn, label: label, palette: palette)
    }

    /// Choice marks are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Updates what the existing button draws and announces, without replacing it or moving focus.
    package func show(isOn: Bool, label: String, palette: ChoiceMarkPalette) {
        self.palette = palette
        choiceLabel = label
        if variant != .details {
            image = Self.image(for: variant, isOn: false, palette: palette)
            alternateImage = Self.image(for: variant, isOn: true, palette: palette)
        }
        // AppKit exposes the cell as the accessible element. An image-only radio can report itself as a
        // checkbox, so apply its role after installing the images.
        cell?.setAccessibilityLabel(label)
        cell?.setAccessibilityRole(accessibilityRole())
        allowsMixedState = false
        isMixed = false
        isChecked = isOn
    }

    /// Shows a checkbox whose value is not known: filled, with a dash in place of the tick, and the native mixed state,
    /// which VoiceOver reads as mixed, so it never looks or reads as unchecked (C-285). A radio, or a details checkbox,
    /// which draws no image, shows unchecked.
    package func showMixed(label: String, palette: ChoiceMarkPalette) {
        show(isOn: false, label: label, palette: palette)
        guard variant.kind == .checkbox, variant != .details else {
            return
        }
        let mixed = Self.mixedImage(for: variant, palette: palette)
        image = mixed
        alternateImage = mixed
        allowsMixedState = true
        state = .mixed
        isMixed = true
        needsDisplay = true
    }

    /// AppKit commits the value on activation. While tracking, shade the image for the committed value.
    private func showPreferencesPress(_ held: Bool) {
        guard let cell = cell as? NativeHeldButtonCell else {
            return
        }
        if held && isEnabled {
            guard cell.heldImage == nil else {
                return
            }
            let pressed = ChoiceMarkPalette(
                on: palette.on.blended(withFraction: Self.pressShade, of: .black) ?? palette.on,
                off: palette.off.blended(withFraction: Self.pressShade, of: .black) ?? palette.off,
                edge: palette.edge, ink: palette.ink)
            cell.heldImage = isMixed ? Self.mixedImage(for: variant, palette: pressed) : Self.image(for: variant, isOn: isChecked, palette: pressed)
        } else {
            cell.heldImage = nil
        }
        needsDisplay = true
    }

    /// Disabling a choice cancels its held appearance.
    override public var isEnabled: Bool {
        didSet {
            if !isEnabled && variant == .preferences(.checkbox) {
                showPreferencesPress(false)
            }
        }
    }

    /// The first click in an inactive window brings it forward before a checkbox can change shared state.
    override open func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The square or circle the system draws its focus ring around.
    override public var focusRingMaskBounds: NSRect {
        switch variant {
        case .preferences, .setup: bounds
        case .details: CGRect(x: 0, y: (bounds.height - variant.side) / 2, width: variant.side, height: variant.side)
        }
    }

    /// Supplies the same shape for the focus ring and the visible mark.
    override public func drawFocusRingMask() {
        Self.outline(for: variant, in: focusRingMaskBounds).fill()
    }

    /// AppKit's held press invalidates the choice without changing its committed value.
    override public func highlight(_ flag: Bool) {
        super.highlight(flag)
        if variant == .details {
            needsDisplay = true
        }
    }

    /// Room details draws directly to keep its exact outline and native press behaviour. Preferences gives the same
    /// mark to AppKit as button images, so AppKit still draws the enabled, disabled and pressed image treatments.
    override public func draw(_ dirtyRect: NSRect) {
        if variant == .details {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let held = InteractionState(isEnabled: isEnabled, isPressed: cell?.isHighlighted == true).plate == .pressed
                Self.drawMark(
                    variant, on: isChecked, in: focusRingMaskBounds, flipped: isFlipped, palette: palette,
                    overlay: held ? palette.pressedOverlay(effectiveAppearance) : nil)
            }
        } else {
            super.draw(dirtyRect)
        }
    }

    /// Renders the mark again using the new appearance's roles.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The choice role retained on the view for accessibility inspection.
    override public func accessibilityRole() -> NSAccessibility.Role? {
        variant.kind == .checkbox ? .checkBox : .radioButton
    }

    /// The same name on the view and the accessible cell.
    override public func accessibilityLabel() -> String? {
        choiceLabel
    }

    /// The button cell supplies AppKit's unchecked, checked or mixed accessibility value.
    override public func accessibilityValue() -> Any? {
        cell?.accessibilityValue()
    }

    /// The same mark as a native button image. FormKit currently uses this for its radio button.
    package static func image(for variant: ChoiceMarkVariant, isOn: Bool, palette: ChoiceMarkPalette) -> NSImage {
        NSImage(size: NSSize(width: variant.side, height: variant.side), flipped: true) { rect in
            drawMark(variant, on: isOn, in: rect, flipped: true, palette: palette)
            return true
        }
    }

    /// The mixed checkbox: the checked fill with a level dash of the tick's width across its middle.
    package static func mixedImage(for variant: ChoiceMarkVariant, palette: ChoiceMarkPalette) -> NSImage {
        NSImage(size: NSSize(width: variant.side, height: variant.side), flipped: true) { rect in
            fill(outline(for: variant, in: rect), with: palette.on, overlay: nil)
            let inset = rect.width * 0.27
            let dash = NSBezierPath()
            dash.move(to: CGPoint(x: rect.minX + inset, y: rect.midY))
            dash.line(to: CGPoint(x: rect.maxX - inset, y: rect.midY))
            dash.lineWidth = variant.check.width
            dash.lineCapStyle = .round
            palette.ink.setStroke()
            dash.stroke()
            return true
        }
    }

    /// The square or circle shared by paint and the native focus mask.
    package static func outline(for variant: ChoiceMarkVariant, in rect: CGRect) -> NSBezierPath {
        switch variant.kind {
        case .checkbox: NSBezierPath(roundedRect: rect, xRadius: variant.radius, yRadius: variant.radius)
        case .radio: NSBezierPath(ovalIn: rect)
        }
    }

    /// The held step overlays the well or checked fill while its edge and tick keep their roles.
    private static func fill(_ shape: NSBezierPath, with ink: NSColor, overlay: NSColor?) {
        ink.setFill()
        shape.fill()
        if let overlay {
            overlay.setFill()
            shape.fill()
        }
    }

    /// Draws the measured checkbox or radio with the host's design colours.
    package static func drawMark(
        _ variant: ChoiceMarkVariant, on: Bool, in rect: CGRect, flipped: Bool, palette: ChoiceMarkPalette, overlay: NSColor? = nil
    ) {
        let border: CGFloat = 1
        let inset = rect.insetBy(dx: border / 2, dy: border / 2)
        if variant.kind == .checkbox && on {
            fill(outline(for: variant, in: rect), with: palette.on, overlay: overlay)
            let points = variant.check
            let tick = NSBezierPath()
            tick.move(to: point(points.start, in: rect, flipped: flipped))
            tick.line(to: point(points.bend, in: rect, flipped: flipped))
            tick.line(to: point(points.end, in: rect, flipped: flipped))
            tick.lineWidth = points.width
            tick.lineCapStyle = variant.roundTick ? .round : .butt
            tick.lineJoinStyle = variant.roundTick ? .round : .miter
            palette.ink.setStroke()
            tick.stroke()
        } else {
            let fill = on ? palette.ink : palette.off
            let edge = on ? palette.on : palette.edge
            let shape: NSBezierPath
            if variant == .setup {
                let insideRadius = variant.radius - border / 2
                shape = NSBezierPath(roundedRect: inset, xRadius: insideRadius, yRadius: insideRadius)
            } else {
                shape = outline(for: variant, in: inset)
            }
            Self.fill(shape, with: fill, overlay: overlay)
            edge.setStroke()
            shape.lineWidth = border
            shape.stroke()
            if on {
                let dot: CGFloat = 8
                palette.on.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: (rect.width - dot) / 2, dy: (rect.height - dot) / 2)).fill()
            }
        }
    }

    /// Places a point from the mark's top edge in the current drawing coordinates.
    private static func point(_ point: CGPoint, in rect: CGRect, flipped: Bool) -> CGPoint {
        CGPoint(x: rect.minX + point.x, y: flipped ? rect.minY + point.y : rect.maxY - point.y)
    }
}
