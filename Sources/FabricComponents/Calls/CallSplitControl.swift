public import AppKit

/// One [Call control] in Slack's huddle toolbar (DESIGN.md 3.25.4): a filled rounded square (radius 8) with its glyph,
/// the large window's 47 pt square with an 18 pt glyph (`huddles/013`) or the small window's 40 pt one with a 16 pt glyph
/// (`huddles/031`, Slack's current mini window). On (the microphone live, the camera on, a share running) the fill is
/// `callControlOn` under the dark `callControlOnGlyph`; off it is `callControlOff` under the white slashed glyph. The
/// microphone and the camera are Slack's splits, 77 pt in the large window (its main segment 42 pt) and 64 pt in the
/// small one (35 pt): the main segment, a hairline divider and the chevron segment, which opens the device menu. The
/// screen share draws Slack's hollow monitor (`CallGlyph.screen`). Disabled, an on fill is dimmed halfway to `callStage`
/// and an off glyph is `disabledGlyph`, so the row shows what a resume restores. The transparent button over the shape
/// takes the click, the focus and VoiceOver.
///
/// ```swift
/// let circle = CallControlCircle(state: state, shape: .large, chevron: true) { control in … }
/// circle.apply(next)
/// ```
open class CallSplitControl: NSView {
    /// The control's size: both are rounded squares of radius 8.
    package enum Shape: Equatable {
        /// The large window's 47 pt square.
        case large
        /// The small window's 40 pt square.
        case small

        /// The side of the shape.
        package var side: CGFloat {
            switch self {
            case .large: CallWindowMetrics.control
            case .small: CallWindowMetrics.smallControl
            }
        }

        /// The width of a split control.
        package var splitWidth: CGFloat {
            switch self {
            case .large: CallWindowMetrics.splitControl
            case .small: CallWindowMetrics.smallSplitControl
            }
        }

        /// The main segment of a split control, before its divider.
        package var splitMain: CGFloat {
            switch self {
            case .large: CallWindowMetrics.splitMain
            case .small: CallWindowMetrics.smallSplitMain
            }
        }

        /// The glyph's point size.
        package var glyphSize: CGFloat {
            switch self {
            case .large: CallVisualMetrics.largeControlGlyph
            case .small: CallVisualMetrics.smallControlGlyph
            }
        }

        /// The screen share monitor's width: Slack's 20 pt in the large window, 18 pt in the small one.
        package var screenWidth: CGFloat {
            switch self {
            case .large: CallVisualMetrics.largeShareGlyph
            case .small: CallVisualMetrics.smallShareGlyph
            }
        }
    }

    /// The button over the shape's main segment.
    private let mainButton: NSButton
    /// The fill of the shape.
    package let disc = NSView()
    /// The glyph.
    package let glyph = NSImageView()
    /// The chevron segment's button, which opens the device menu; nil without a segment.
    private let chevronButton: NSButton?
    /// The chevron's glyph.
    package let chevronGlyph = NSImageView()
    /// The divider between the segments.
    private let divider = NSView()
    /// What each segment lays over the shape's fill, clipped to the shape's rounded corners: the on fill while its menu
    /// is open, and over that black at the pressed step while it is pressed.
    private let overlays = (main: (fill: CALayer(), shade: CALayer()), chevron: (fill: CALayer(), shade: CALayer()))
    /// The segments whose menu shows now.
    package private(set) var openSegments: Set<Segment> = []
    /// The native cells currently pressing their own segments.
    private var pressedSegments: Set<Segment> = []

    /// A segment of the control.
    package enum Segment: Hashable, Sendable {
        /// The main segment: the control itself, More's menu.
        case main
        /// The chevron segment of a split control: its device menu.
        case chevron
    }

    /// How a segment is drawn now.
    package enum SegmentLook: Equatable, Sendable {
        /// The state's fill.
        case rest
        /// Black at the pressed step over the fill, while AppKit holds the segment pressed, or while the menu of a
        /// segment already drawn in the on fill is open.
        case pressed
        /// The on fill and its dark glyph while the segment's menu is open: Slack's open overflow and open chevron
        /// (`huddles/025`, `huddles/023`).
        case open
        /// The open look with black at the pressed step over it, pressed again while its menu is open.
        case openPressed
    }
    /// The visual on/off state, independently of availability.
    private var isOn = false
    /// The measured control size.
    package var shape: Shape {
        didSet {
            if shape != oldValue {
                needsLayout = true
                paint()
            }
        }
    }
    /// Resolves the control plate and ink roles in the host appearance.
    private let colours: (NSAppearance) -> CallSplitColours

    /// Adds a native main button, and a separate native device button where available.
    package init(
        shape: Shape, main: NSButton, chevron: NSButton?, chevronImage: NSImage?,
        colours: @escaping (NSAppearance) -> CallSplitColours
    ) {
        self.shape = shape
        self.mainButton = main
        self.chevronButton = chevron
        self.colours = colours
        super.init(frame: CGRect(x: 0, y: 0, width: shape.side, height: shape.side))
        wantsLayer = true
        disc.wantsLayer = true
        disc.layer?.cornerCurve = .continuous
        disc.layer?.masksToBounds = true
        for layer in [overlays.main.fill, overlays.main.shade, overlays.chevron.fill, overlays.chevron.shade] {
            disc.layer?.addSublayer(layer)
        }
        disc.setAccessibilityElement(false)
        glyph.imageScaling = .scaleNone
        glyph.imageAlignment = .alignCenter
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        main.isBordered = false
        main.isTransparent = true
        addSubview(disc)
        addSubview(glyph)
        addSubview(main)
        if let chevron {
            divider.wantsLayer = true
            divider.setAccessibilityElement(false)
            chevronGlyph.imageScaling = .scaleNone
            chevronGlyph.setAccessibilityElement(false)
            chevronGlyph.cell?.setAccessibilityElement(false)
            chevronGlyph.image = chevronImage
            chevron.title = ""
            chevron.isBordered = false
            chevron.isTransparent = true
            addSubview(divider)
            addSubview(chevronGlyph)
            addSubview(chevron)
        }
    }

    /// Controls are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Whether the control draws Slack's split: the microphone and the camera, with their chevron segments.
    private var isSplit: Bool {
        chevronButton != nil
    }

    /// The control's width: the shape's side, or Slack's split (77 pt large, 64 pt small).
    package var width: CGFloat {
        isSplit ? shape.splitWidth : shape.side
    }

    /// Updates the visual toggle, action availability and glyph as one state.
    package func showFace(isOn: Bool, enabled: Bool, image: NSImage?) {
        self.isOn = isOn
        mainButton.isEnabled = enabled
        chevronButton?.isEnabled = enabled
        glyph.image = image
        paint()
        needsLayout = true
    }

    /// Lays the segments out.
    override public func layout() {
        super.layout()
        let side = shape.side
        disc.frame = bounds
        disc.layer?.cornerRadius = CallWindowMetrics.controlRadius
        let mainWidth = isSplit ? shape.splitMain : side
        let main = CGRect(x: 0, y: 0, width: mainWidth, height: bounds.height)
        glyph.frame = main
        mainButton.frame = main
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let chevronFrame = isSplit ? CGRect(x: mainWidth, y: 0, width: max(0, bounds.width - mainWidth), height: bounds.height) : .zero
        for (layer, frame) in [(overlays.main.fill, main), (overlays.main.shade, main), (overlays.chevron.fill, chevronFrame), (overlays.chevron.shade, chevronFrame)] {
            layer.frame = frame
        }
        CATransaction.commit()
        guard let chevron = chevronButton else {
            return
        }
        let dividerInset = shape == .large ? CallVisualMetrics.splitLargeInset : CallVisualMetrics.splitSmallInset
        divider.frame = CGRect(x: mainWidth, y: dividerInset, width: CallVisualMetrics.splitDividerWidth, height: max(0, bounds.height - 2 * dividerInset))
        let segment = CGRect(x: mainWidth + CallVisualMetrics.splitDividerWidth, y: 0, width: max(0, bounds.width - mainWidth - CallVisualMetrics.splitDividerWidth), height: bounds.height)
        chevronGlyph.frame = segment
        chevron.frame = segment
    }

    /// Resolves the colours in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The fill's and the glyphs' colours.
    private func paint() {
        let roles = colours(effectiveAppearance)
        let fill: NSColor =
            if isOn {
                mainButton.isEnabled ? roles.onPlate : roles.onPlate.blended(withFraction: CallVisualMetrics.disabledPlateBlend, of: roles.stage) ?? roles.onPlate
            } else {
                roles.offPlate
            }
        disc.layer?.backgroundColor = fill.cgColor
        divider.layer?.backgroundColor = ink(roles).withAlphaComponent(CallVisualMetrics.splitDividerOpacity).cgColor
        paintSegments()
    }

    /// How `segment` is drawn now: pressed while AppKit holds its button pressed, open while its menu shows.
    package func look(of segment: Segment) -> SegmentLook {
        let pressed = pressedSegments.contains(segment)
        let open = openSegments.contains(segment)
        switch (open && !isOn, pressed || open) {
        case (true, _): return pressed ? .openPressed : .open
        case (false, true): return .pressed
        case (false, false): return .rest
        }
    }

    /// Redraws the held segment from either native cell highlight route.
    package func setPressed(_ pressed: Bool, _ segment: Segment) {
        if pressed {
            pressedSegments.insert(segment)
        } else {
            pressedSegments.remove(segment)
        }
        paintSegments()
    }

    /// Marks `segment`'s menu open or closed: an open segment keeps the open look until its menu closes.
    package func setOpen(_ open: Bool, _ segment: Segment) {
        let before = openSegments
        if open {
            openSegments.insert(segment)
        } else {
            openSegments.remove(segment)
        }
        if openSegments != before {
            paintSegments()
        }
    }

    /// Each segment's overlay and glyph colour for its look; nothing is laid out, only two layers' colours and the
    /// glyphs' tint change.
    private func paintSegments() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let roles = colours(effectiveAppearance)
        for (segment, overlay, image) in [(Segment.main, overlays.main, glyph), (.chevron, overlays.chevron, chevronGlyph)] {
            let look = look(of: segment)
            let open = look == .open || look == .openPressed
            overlay.fill.backgroundColor = open ? roles.onPlate.cgColor : nil
            overlay.shade.backgroundColor = look == .pressed || look == .openPressed ? roles.pressed.cgColor : nil
            image.contentTintColor = open ? roles.onInk : ink(roles)
        }
        CATransaction.commit()
    }

    /// The glyph's colour for the current switch state.
    package var ink: NSColor { ink(colours(effectiveAppearance)) }

    /// Applies the state to its semantic ink roles.
    private func ink(_ roles: CallSplitColours) -> NSColor {
        if isOn { return roles.onInk }
        return mainButton.isEnabled ? roles.offInk : roles.disabledInk
    }
}

/// Semantic colours for a call's native split or single control.
package struct CallSplitColours {
    /// Activated switch or open menu plate.
    let onPlate: NSColor
    /// Off or untoggled plate.
    let offPlate: NSColor
    /// The stage beneath this control.
    let stage: NSColor
    /// Ink over the on plate.
    let onInk: NSColor
    /// Ink in the available off state.
    let offInk: NSColor
    /// Ink where an off action is currently disabled.
    let disabledInk: NSColor
    /// The pressed overlay.
    let pressed: NSColor

    /// Supplies the display roles as resolved for the current appearance.
    package init(onPlate: NSColor, offPlate: NSColor, stage: NSColor, onInk: NSColor, offInk: NSColor, disabledInk: NSColor, pressed: NSColor) {
        self.onPlate = onPlate
        self.offPlate = offPlate
        self.stage = stage
        self.onInk = onInk
        self.offInk = offInk
        self.disabledInk = disabledInk
        self.pressed = pressed
    }
}
