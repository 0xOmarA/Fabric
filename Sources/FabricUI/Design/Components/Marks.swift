package import AppKit
internal import FabricPresentation

/// Where a count pill sits, which picks its roles and size (DESIGN.md C29).
nonisolated package enum CountPillStyle: Sendable, Hashable, CaseIterable {
    /// A list row's count slot: `listCountPill` with `listCountText`.
    case list
    /// On the selected row: inverted, the fill `listSelectedText` and the digits `listSelected`.
    case listSelected
    /// On the selected row while the window is not key: the fill `listSelectedInactiveText` and the digits the
    /// pane's opaque wash, so the pill stays legible on the receded pill (C29).
    case listSelectedInactive
    /// A rail tile's top trailing corner: `railBadge` with `railBadgeText`, 17 pt.
    case rail
    /// An icon-only row: a 14 pt pill holding `at` 9 pt Bold.
    case iconOnly
}

/// A count or mention pill (C29): a capsule at least as wide as it is tall, the count in tabular Bold digits, a mention
/// pill leading with `at` 1.5 pt before the count. Not an accessibility element: the row's or tile's label reads the
/// exact number.
package final class CountPillView: NSView {
    /// The pill's style.
    package let style: CountPillStyle
    /// The list size, for list pills.
    package let listSize: ListSize
    /// The count shown; 0 hides the pill.
    package private(set) var count: Int
    /// Whether the pill leads with `at` (the room has highlights).
    package private(set) var isMention: Bool
    /// The digits.
    package let label = NSTextField(labelWithString: "")
    /// The `at` symbol of a mention pill.
    package let at = NSImageView()
    /// The locale the digits are in.
    package var locale = Locale.current {
        didSet { update(count: count, isMention: isMention) }
    }

    /// A pill of `style`.
    package init(style: CountPillStyle, count: Int, isMention: Bool = false, listSize: ListSize = .medium) {
        self.style = style
        self.count = count
        self.isMention = isMention
        self.listSize = listSize
        super.init(frame: .zero)
        wantsLayer = true
        label.alignment = .center
        label.setAccessibilityElement(false)
        at.setAccessibilityElement(false)
        addSubview(label)
        addSubview(at)
        setAccessibilityElement(false)
        update(count: count, isMention: isMention)
    }

    /// Pills are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The pill's height (2.5: 18 pt list at medium, 17 pt rail, 14 pt icon-only).
    package var height: CGFloat {
        switch style {
        case .list, .listSelected, .listSelectedInactive: FabricMetric.listCountPillHeight(listSize)
        case .rail: MetricToken.railBadge.numbers[0]
        case .iconOnly: 14
        }
    }

    /// The side padding (2.5: 5.5 pt list, 5 pt rail).
    package var padding: CGFloat {
        switch style {
        case .list, .listSelected, .listSelectedInactive: FabricMetric.listCountPillPadding
        case .rail: MetricToken.railBadge.numbers[2]
        case .iconOnly: 2.5
        }
    }

    /// The digits' font.
    private var font: NSFont {
        switch style {
        case .list, .listSelected, .listSelectedInactive: FabricFont.font(.listCount, list: listSize)
        case .rail: FabricFont.font(.railBadge)
        case .iconOnly: FabricFont.font(size: 9, weight: .bold, design: .monospacedDigits)
        }
    }

    /// The `at` symbol's use (2.8: 10 bold in count pills, 9 bold in icon-only marks).
    private var atSymbol: SymbolUse {
        SymbolUse(.at, style == .iconOnly ? 9 : 10, .bold)
    }

    /// The gap between `at` and the count.
    package static let atGap: CGFloat = 1.5

    /// Shows a new count; the change crossfades in production over `quick`.
    package func update(count: Int, isMention: Bool) {
        self.count = count
        self.isMention = isMention
        label.font = font
        label.stringValue = style == .iconOnly ? "" : (CountFormat.badge(count, locale: locale) ?? "")
        at.image = isMention ? FabricSymbol.image(atSymbol) : nil
        at.isHidden = !isMention
        isHidden = count <= 0 && !isMention
        setFrameSize(fittingSize)
        needsLayout = true
    }

    /// The pill's natural size: at least as wide as it is tall, and a circle for one digit alone.
    override package var fittingSize: NSSize {
        pillSize()
    }

    /// The size `fittingSize` reports.
    private func pillSize() -> NSSize {
        label.sizeToFit()
        if !isMention, label.stringValue.count <= 1 {
            return NSSize(width: height, height: height)
        }
        let atWidth = isMention ? (at.image?.size.width ?? 0) + (label.stringValue.isEmpty ? 0 : Self.atGap) : 0
        let width = max(height, label.frame.width + atWidth + 2 * padding)
        return NSSize(width: width.rounded(.up), height: height)
    }

    /// Lays out the symbol and digits and applies the roles.
    override package func layout() {
        super.layout()
        label.sizeToFit()
        let atSize = isMention ? (at.image?.size ?? .zero) : .zero
        let gap = isMention && !label.stringValue.isEmpty ? Self.atGap : 0
        let contentWidth = atSize.width + gap + label.frame.width
        var x = (bounds.width - contentWidth) / 2
        at.frame = CGRect(x: x, y: (bounds.height - atSize.height) / 2, width: atSize.width, height: atSize.height)
        x += atSize.width + gap
        label.frame.origin = CGPoint(x: x, y: (bounds.height - label.frame.height) / 2)
        layer?.cornerRadius = bounds.height / 2
        applyColours()
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The fill and ink roles of the style.
    package var roles: PillRoles {
        switch style {
        case .list, .iconOnly: PillRoles(fill: .listCountPill, ink: .listCountText)
        case .listSelected: PillRoles(fill: .listSelectedText, ink: .listSelected)
        case .listSelectedInactive: PillRoles(fill: .listSelectedInactiveText, ink: .listWashOpaque)
        case .rail: PillRoles(fill: .railBadge, ink: .railBadgeText)
        }
    }

    /// Applies the style's roles in the current appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        let roles = roles
        layer?.backgroundColor = FabricColor.resolved(roles.fill, in: appearance).color.cgColor
        let ink = FabricColor.resolved(roles.ink, in: appearance).color
        label.textColor = ink
        at.contentTintColor = ink
    }
}

/// A pill's fill and ink.
nonisolated package struct PillRoles: Sendable, Hashable {
    /// The capsule's fill.
    package let fill: ThemeColourRole
    /// The digits and the `at` symbol.
    package let ink: ThemeColourRole
}

/// The dots of C29: the unread dot (Differentiate Without Color), the hollow dot (unread with alerts hidden), the
/// invitation dot, the rail dot and the Threads tab's dot.
nonisolated package enum DotKind: Sendable, Hashable, CaseIterable {
    /// 6 pt filled, `listTextUnread`.
    case unread
    /// 6 pt ring, 1.5 pt stroke (2 pt under Increase Contrast), `listMeta`.
    case hollow
    /// 8 pt filled, `listCountPill`.
    case invitation
    /// 10 pt filled, `railDot`.
    case rail
    /// 6 pt filled, `accent`.
    case tab
    /// Any dot on the selected row: `listSelectedText`.
    case onSelected

    /// The diameter.
    package var diameter: CGFloat {
        switch self {
        case .unread, .hollow, .tab, .onSelected: MetricToken.unreadDot.numbers[0]
        case .invitation: MetricToken.invitationDot.numbers[0]
        case .rail: MetricToken.railDot.numbers[0]
        }
    }

    /// The role.
    package var role: PaintRole {
        switch self {
        case .unread: .theme(.listTextUnread)
        case .hollow: .theme(.listMeta)
        case .invitation: .theme(.listCountPill)
        case .rail: .theme(.railDot)
        case .tab: .fixed(.accent)
        case .onSelected: .theme(.listSelectedText)
        }
    }
}

/// One dot of C29, drawn as a shape layer.
package final class UnreadDotView: NSView {
    /// The dot's kind.
    package let kind: DotKind
    /// The display options (Increase Contrast thickens the hollow ring).
    package let contrast: ContrastSetting
    /// The dot's shape.
    private let shape = CAShapeLayer()

    /// A dot of `kind`.
    package init(kind: DotKind, contrast: ContrastSetting = .standard) {
        self.kind = kind
        self.contrast = contrast
        super.init(frame: CGRect(x: 0, y: 0, width: kind.diameter, height: kind.diameter))
        wantsLayer = true
        layer?.addSublayer(shape)
        setAccessibilityElement(false)
        applyLook()
    }

    /// Dots are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The hollow ring's stroke.
    package var strokeWidth: CGFloat {
        contrast == .increased ? 2 : 1.5
    }

    /// Re-resolves the colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Draws the dot.
    private func applyLook() {
        let colour = FabricColor.resolved(kind.role, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor
        shape.frame = bounds
        if kind == .hollow {
            shape.path = Shapes.ellipse(bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2))
            shape.fillColor = nil
            shape.strokeColor = colour
            shape.lineWidth = strokeWidth
        } else {
            shape.path = Shapes.ellipse(bounds)
            shape.fillColor = colour
            shape.strokeColor = nil
        }
    }
}

/// The typing dots (C29, C59): three 3 pt dots, 2 pt apart (13 pt wide), cycling over `typingCycle` with phases 0,
/// 0.2 and 0.4 s between 35 and 100 percent opacity; still at 60 percent under Reduce Motion.
package final class TypingDotsView: NSView {
    /// The dots, leading first.
    package let dots: [CALayer] = (0..<3).map { _ in CALayer() }
    /// The role the dots take.
    package let role: PaintRole
    /// Whether the dots animate.
    package let motion: MotionSetting

    /// Typing dots in `role`.
    package init(role: PaintRole = .theme(.listMeta), motion: MotionSetting) {
        self.role = role
        self.motion = motion
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.dot))
        wantsLayer = true
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index) * (Self.dot + Self.gap), y: 0, width: Self.dot, height: Self.dot)
            dot.cornerRadius = Self.dot / 2
            layer?.addSublayer(dot)
        }
        setAccessibilityElement(false)
        applyLook()
    }

    /// Dots are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// One dot's diameter.
    package static let dot: CGFloat = 3
    /// The gap between dots.
    package static let gap: CGFloat = 2
    /// The whole width, 13 pt.
    package static let width: CGFloat = 3 * dot + 2 * gap

    /// Re-resolves the colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Colours the dots and starts or holds their cycle.
    private func applyLook() {
        let colour = FabricColor.resolved(role, in: DesignAppearance(effectiveAppearance)).color.cgColor
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = colour
            dot.removeAllAnimations()
            switch motion {
            case .reduced:
                dot.opacity = FabricMotion.reducedTypingOpacity
            case .standard:
                dot.opacity = FabricMotion.typingOpacity.lowerBound
                let cycle = CAKeyframeAnimation(keyPath: AnimatedProperty.opacity.rawValue)
                cycle.values = [FabricMotion.typingOpacity.lowerBound, FabricMotion.typingOpacity.upperBound, FabricMotion.typingOpacity.lowerBound]
                cycle.keyTimes = [0, 0.5, 1]
                cycle.duration = MotionToken.typingCycle.seconds
                cycle.repeatCount = .infinity
                cycle.timeOffset = FabricMotion.typingPhases.indices.contains(index) ? FabricMotion.typingPhases[index] : 0
                dot.add(cycle, forKey: AnimatedProperty.opacity.rawValue)
            }
        }
    }
}
