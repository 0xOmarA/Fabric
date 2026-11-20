package import AppKit
package import FabricComponents
package import FabricPresentation

/// The row a list mark is drawn on (C29): marks keep their list colours on the pane and the hover pill; on the
/// selected row every mark in a list colour takes the selected pair, and while the window is not key the receded
/// pair (`listSelectedInactiveText`).
nonisolated package enum MarkRow: Sendable, Hashable, CaseIterable {
    /// The pane or the hover pill: the mark's own list roles.
    case unselected
    /// The selected row of the key window.
    case selected
    /// The selected row of a window that is not key.
    case selectedInactive
}

/// Where a count pill sits, which picks its roles and size (DESIGN.md C29).
nonisolated package enum CountPillStyle: Sendable, Hashable, CaseIterable {
    /// A list row's count slot: `listCountPill` with `listCountText`; on the selected row inverted, the fill
    /// `listSelectedText` and the digits `listSelected`; on the selected row of a window that is not key, the fill
    /// `listSelectedInactiveText` and the digits the pane's opaque wash, so the pill stays legible on the receded pill.
    case list(MarkRow)
    /// A rail tile's top trailing corner: `railBadge` with `railBadgeText`, 17 pt.
    case rail
    /// An icon-only row: a 14 pt pill holding `at` 9 pt Bold, in the list pill's roles for its row.
    case iconOnly(MarkRow)

    /// Every style, each list style on each row.
    package static let allCases: [CountPillStyle] = MarkRow.allCases.map(CountPillStyle.list) + [.rail] + MarkRow.allCases.map(CountPillStyle.iconOnly)

    /// Whether the pill is an icon-only row's mark.
    package var isIconOnly: Bool {
        if case .iconOnly = self {
            return true
        }
        return false
    }
}

/// What a list row's count slot shows for a room (DESIGN.md 3.4.4, C29): the highlight count with "@" while the
/// room has highlights, otherwise its notification count, and no pill for a room that is unread with neither (a
/// quiet unread or a marked-unread room shows its dot instead, [C34]).
nonisolated package enum CountMark: Sendable, Hashable {
    /// No pill.
    case none
    /// The notification count.
    case count(Int)
    /// The highlight count, led by "@".
    case mention(Int)

    /// The mark of a room's badge, which DC's counts decide (`RoomBadge`).
    package init(_ badge: RoomBadge) {
        switch badge {
        case .highlight(let count): self = .mention(count.value)
        case .notify(let count): self = .count(count.value)
        case .quiet, .markedUnread, .none, .notCounted: self = .none
        }
    }
}

/// Adapts a room or rail count and its theme roles to the kit's passive C29 badge.
package final class CountPillView: CountBadgeView {
    /// The placement of the pill.
    package let style: CountPillStyle
    /// The density of the surrounding list.
    package let listSize: ListSize
    /// The exact count, before localization and capping.
    package private(set) var count: Int
    /// Whether a mention symbol precedes the digits.
    package private(set) var isMention: Bool
    /// The locale used for the badge's displayed count.
    package var locale = Locale.current {
        didSet { update(count: count, isMention: isMention) }
    }
    /// The display options' contrast.
    package let contrast: ContrastSetting

    /// The measured gap between a mention symbol and its digits.
    package static var atGap: CGFloat { CountBadgeView.glyphGap }

    /// The native digits for callers and render checks that inspect the existing list adapter.
    package var label: NSTextField { digitsLabel }
    /// The decorative symbol in the rendered badge.
    package var at: NSImageView { symbol }
    /// The symbol's visible frame after layout.
    package var atGlyphFrame: CGRect? { glyphFrame }
    /// The digits' frame after layout.
    package var digitsFrame: CGRect? { digitFrame }

    /// A count in the placement's existing palette and density.
    package init(style: CountPillStyle, count: Int, isMention: Bool = false, listSize: ListSize = .medium, contrast: ContrastSetting = .standard) {
        self.style = style
        self.count = count
        self.isMention = isMention
        self.listSize = listSize
        self.contrast = contrast
        let roles = Self.roles(for: style)
        super.init(style: Self.badgeStyle(for: style, listSize: listSize)) { native in
            let appearance = DesignAppearance(native, contrast: contrast)
            return CountBadgeColours(
                fill: FabricColor.resolved(roles.fill, in: appearance).color, ink: FabricColor.resolved(roles.ink, in: appearance).color)
        }
        update(count: count, isMention: isMention)
    }

    /// Pills are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The badge's existing height.
    package var height: CGFloat { badgeStyle.height }
    /// The badge's existing side padding.
    package var padding: CGFloat { badgeStyle.padding }
    /// The badge's existing minimum width.
    package var minimumWidth: CGFloat { badgeStyle.minimumWidth }

    /// Shows the count projected from the room's badge facts.
    package func show(_ mark: CountMark) {
        switch mark {
        case .none: update(count: 0, isMention: false)
        case .count(let count): update(count: count, isMention: false)
        case .mention(let count): update(count: count, isMention: true)
        }
    }

    /// Localizes the count and supplies its measured mention symbol.
    package func update(count: Int, isMention: Bool) {
        self.count = count
        self.isMention = isMention
        let digits = CountFormat.badge(count, locale: locale).map { NSAttributedString(string: $0, attributes: [.font: font]) }
        let glyph: CountBadgeGlyph?
        if isMention {
            let symbol = SymbolUse(.at, style.isIconOnly ? 9 : 10, .bold)
            glyph = FabricSymbol.image(symbol).map { CountBadgeGlyph(image: $0, ink: GlyphInk.bounds(of: $0, key: symbol)) }
        } else {
            glyph = nil
        }
        super.show(style: badgeStyle, digits: digits, glyph: glyph)
    }

    /// The existing list and rail text roles.
    private var font: NSFont {
        switch style {
        case .list: FabricFont.font(.listCount, list: listSize)
        case .rail: FabricFont.font(.railBadge)
        case .iconOnly: FabricFont.font(size: 9, weight: .bold, design: .monospacedDigits)
        }
    }

    /// The kit's measure for this placement.
    private var badgeStyle: CountBadgeStyle { Self.badgeStyle(for: style, listSize: listSize) }

    /// Translates the existing list and rail metrics into the kit's capsule measurements.
    private static func badgeStyle(for style: CountPillStyle, listSize: ListSize) -> CountBadgeStyle {
        switch style {
        case .list:
            let height = FabricMetric.listCountPillHeight(listSize)
            let numbers = MetricToken.listCountPill.numbers
            let width = (height * numbers[1] / numbers[0]).rounded()
            return .notification(height: height, minimumWidth: width, padding: FabricMetric.listCountPillPadding)
        case .rail:
            let numbers = MetricToken.railBadge.numbers
            return .notification(height: numbers[0], minimumWidth: numbers[0], padding: numbers[2])
        case .iconOnly:
            return .iconOnly
        }
    }

    /// The role pair the row or rail supplies to the renderer.
    package var roles: PillRoles { Self.roles(for: style) }

    /// The existing inversions for a selected or inactive row.
    private static func roles(for style: CountPillStyle) -> PillRoles {
        switch style {
        case .list(.unselected), .iconOnly(.unselected): PillRoles(fill: .listCountPill, ink: .listCountText)
        case .list(.selected), .iconOnly(.selected): PillRoles(fill: .listSelectedText, ink: .listSelected)
        case .list(.selectedInactive), .iconOnly(.selectedInactive): PillRoles(fill: .listSelectedInactiveText, ink: .listWashOpaque)
        case .rail: PillRoles(fill: .railBadge, ink: .railBadgeText)
        }
    }
}

/// The Settings adapter projects its count, security dot and row role into the same count badge.
package final class SettingsCountBadgeView: CountBadgeView {
    /// Installs an empty badge for a Settings pane row.
    package init() {
        super.init(style: .hidden) { _ in CountBadgeColours(fill: .clear, ink: .clear) }
    }

    /// Badges are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the current badge. Only selection in the key window inverts the Settings colours.
    package func show(_ badge: SettingsBadge?, onSelectedRow: Bool, contrast: ContrastSetting = .standard) {
        let style: CountBadgeStyle
        let digits: NSAttributedString?
        let restingFill: ColourRole
        switch badge {
        case .count(let count):
            style = .settingsCount
            var attributes = FabricFont.attributes(.prefsNavAccountDetail)
            attributes[.font] = FabricFont.font(size: 11, weight: .bold, design: .standard)
            digits = NSAttributedString(string: String(count), attributes: attributes)
            restingFill = .prefsNavSelected
        case .dot:
            style = .settingsDot
            digits = nil
            restingFill = .securityMark
        case nil:
            style = .hidden
            digits = nil
            restingFill = .securityMark
        }
        super.show(style: style, digits: digits) { native in
            let appearance = DesignAppearance(native, contrast: contrast)
            return CountBadgeColours(
                fill: FabricColor.resolved(onSelectedRow ? .prefsNavSelectedText : restingFill, in: appearance).color,
                ink: FabricColor.resolved(onSelectedRow ? .prefsNavSelected : .prefsNavSelectedText, in: appearance).color)
        }
    }
}

/// A pill's fill and ink.
nonisolated package struct PillRoles: Sendable, Hashable {
    /// The capsule's fill.
    package let fill: ThemeColourRole
    /// The digits and the `at` symbol.
    package let ink: ThemeColourRole
}

/// The list dots of C29, by shape: each keeps its shape and size on every row, so Differentiate Without Color still
/// tells them apart on the selected row, where only their colour changes.
nonisolated package enum ListDot: Sendable, Hashable, CaseIterable {
    /// 6 pt filled, `listTextUnread`: unread, with Differentiate Without Color and no count.
    case unread
    /// 6 pt ring, 1.5 pt stroke (2 pt under Increase Contrast), `listMeta`: unread with alerts hidden.
    case hollow
    /// 8 pt filled, `listCountPill`: a pending invitation.
    case invitation
    /// 8 pt filled, `listCountPill`, at an icon-only row's avatar corner: any unread that is not a highlight.
    case iconOnly
}

/// The dots of C29: the list dots on their row, the rail dot and the Threads tab's dot.
nonisolated package enum DotKind: Sendable, Hashable, CaseIterable {
    /// A list dot on a row; its colour follows the row (the selected pair on the selected row).
    case list(ListDot, on: MarkRow)
    /// 10 pt filled, `railDot`.
    case rail
    /// 6 pt filled, `accent`.
    case tab

    /// Every dot: each list dot on each row, then the rail and tab dots.
    package static let allCases: [DotKind] = ListDot.allCases.flatMap { dot in MarkRow.allCases.map { DotKind.list(dot, on: $0) } } + [.rail, .tab]

    /// The diameter.
    package var diameter: CGFloat {
        switch self {
        case .list(.unread, _), .list(.hollow, _), .tab: MetricToken.unreadDot.numbers[0]
        case .list(.invitation, _), .list(.iconOnly, _): MetricToken.invitationDot.numbers[0]
        case .rail: MetricToken.railDot.numbers[0]
        }
    }

    /// Whether the dot is a ring rather than a disc.
    package var isHollow: Bool {
        if case .list(.hollow, _) = self {
            return true
        }
        return false
    }

    /// The role.
    package var role: PaintRole {
        switch self {
        case .list(.unread, .unselected): .theme(.listTextUnread)
        case .list(.hollow, .unselected): .theme(.listMeta)
        case .list(.invitation, .unselected), .list(.iconOnly, .unselected): .theme(.listCountPill)
        case .list(_, .selected): .theme(.listSelectedText)
        case .list(_, .selectedInactive): .theme(.listSelectedInactiveText)
        case .rail: .theme(.railDot)
        case .tab: .fixed(.accent)
        }
    }

    /// A name for gallery states and test reports ("hollow-selected", "rail").
    package var name: String {
        switch self {
        case .list(let dot, .unselected): "\(dot)"
        case .list(let dot, .selected): "\(dot)-selected"
        case .list(let dot, .selectedInactive): "\(dot)-selected-inactive"
        case .rail: "rail"
        case .tab: "tab"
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
        if kind.isHollow {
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

/// The typing dots (C29, C59): three 3 pt dots, 2 pt apart (13 pt wide; the typing line's are 4 pt), cycling over
/// `typingCycle` with phases 0, 0.2 and 0.4 s between 35 and 100 percent opacity; still at 60 percent under Reduce Motion.
package final class TypingDotsView: NSView {
    /// The dots, leading first.
    package let dots: [CALayer] = (0..<3).map { _ in CALayer() }
    /// The role the dots take.
    package let role: PaintRole
    /// Whether the dots animate.
    package let motion: MotionSetting
    /// The display options' contrast: the role's increased-contrast value under Increase Contrast (2.9.9).
    package let contrast: ContrastSetting
    /// One dot's diameter: `dot` in a list row's trailing slot, 4 pt in the typing line (C59).
    package let diameter: CGFloat

    /// Typing dots of `diameter` in `role`.
    package init(role: PaintRole = .theme(.listMeta), motion: MotionSetting, contrast: ContrastSetting = .standard, diameter: CGFloat = TypingDotsView.dot) {
        self.role = role
        self.motion = motion
        self.contrast = contrast
        self.diameter = diameter
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width(of: diameter), height: diameter))
        wantsLayer = true
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index) * (diameter + Self.gap), y: 0, width: diameter, height: diameter)
            dot.cornerRadius = diameter / 2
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
    package static let width: CGFloat = width(of: dot)

    /// The whole width of three dots of `diameter` with their gaps.
    package static func width(of diameter: CGFloat) -> CGFloat {
        3 * diameter + 2 * gap
    }

    /// The moment of the cycle the dots' model values hold, the leading dot's peak: what a still capture of animating
    /// dots shows (renders draw model values), so it reads as the wave at full strength rather than three dots at the
    /// cycle's floor.
    package static let stillMoment: CFTimeInterval = MotionToken.typingCycle.seconds / 2

    /// Dot `index`'s opacity at `time` into the cycle: `typingCycle` runs from 35 percent up to 100 at its middle and
    /// back, and each dot is its phase (0, 0.2, 0.4 s) further along.
    package static func opacity(ofDot index: Int, at time: CFTimeInterval) -> Float {
        let duration = MotionToken.typingCycle.seconds
        let phase = FabricMotion.typingPhases.indices.contains(index) ? FabricMotion.typingPhases[index] : 0
        let fraction = (time + phase).truncatingRemainder(dividingBy: duration) / duration
        let rise = fraction <= 0.5 ? fraction / 0.5 : (1 - fraction) / 0.5
        let range = FabricMotion.typingOpacity
        return range.lowerBound + (range.upperBound - range.lowerBound) * Float(rise)
    }

    /// Re-resolves the colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Colours the dots and starts or holds their cycle.
    private func applyLook() {
        let colour = FabricColor.resolved(role, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = colour
            dot.removeAllAnimations()
            switch motion {
            case .reduced:
                dot.opacity = FabricMotion.reducedTypingOpacity
            case .standard:
                dot.opacity = Self.opacity(ofDot: index, at: Self.stillMoment)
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

/// An image view that is never an accessibility element and has no label: a mark's glyph, whose meaning is in the
/// label of its row or tile (C29), so the system's description of the symbol ("connect" for `at`) is never read.
package final class DecorativeImageView: NSImageView {
    /// An image VoiceOver skips: its cell, the element VoiceOver reads of an image view, is not one either.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cell?.setAccessibilityElement(false)
    }

    /// Images are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Not an element.
    override package func isAccessibilityElement() -> Bool {
        false
    }

    /// No label.
    override package func accessibilityLabel() -> String? {
        nil
    }
}

/// The play mark on a video tile. The tile handles the press and speaks its own label.
final class VideoPlayMark: NSImageView {
    /// The circle's usual side (DESIGN C42).
    static let side: CGFloat = 44

    /// A white play symbol on a dim circle.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        image = FabricSymbol.image(SymbolUse(.playFill, 17))
        imageScaling = .scaleNone
        contentTintColor = FabricColor.color(.viewerText)
        wantsLayer = true
        hideFromVoiceOver()
        updateLayer()
    }

    /// Marks are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The tile receives presses through the mark.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Centres the circle in the part of the tile free of other badges.
    func centre(in area: NSRect) {
        let side = min(Self.side, area.width, area.height)
        frame = NSRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
        layer?.cornerRadius = side / 2
    }

    /// Refreshes the circle for the current appearance.
    override func updateLayer() {
        super.updateLayer()
        let appearance = DesignAppearance(effectiveAppearance)
        layer?.backgroundColor = FabricColor.resolved(.mediaDim, in: appearance).color.cgColor
    }

    /// Draws the circle through its layer.
    override var wantsUpdateLayer: Bool {
        true
    }

    /// Follows a change of appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayer()
    }
}

/// Where a symbol image's ink lies inside it. A symbol image carries side bearings and padding (the 10 pt `at` is a 13 pt
/// image), and its alignment rectangle is not its ink, so a mark that puts a fixed gap after a glyph measures the
/// glyph's drawn pixels once per use and keeps the answer.
@MainActor
enum GlyphInk {
    /// The ink found so far, by use.
    private static var found: [SymbolUse: CGRect] = [:]
    /// Pixels per point of the measurement.
    private static let scale = 4

    /// The ink of `image` (drawn for `key`) in the image's points, y up; the whole image when nothing draws.
    static func bounds(of image: NSImage, key: SymbolUse) -> CGRect {
        if let known = found[key] {
            return known
        }
        let whole = CGRect(origin: .zero, size: image.size)
        let width = Int((image.size.width * CGFloat(scale)).rounded(.up)), height = Int((image.size.height * CGFloat(scale)).rounded(.up))
        guard let rep = try? GalleryRenderer.blankBitmap(pixelsWide: width, pixelsHigh: height), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return whole
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else {
            return whole
        }
        let unit = 1 / CGFloat(scale)
        let ink = CGRect(
            x: CGFloat(minX) * unit, y: image.size.height - CGFloat(maxY &+ 1) * unit, width: CGFloat(maxX &- minX &+ 1) * unit,
            height: CGFloat(maxY &- minY &+ 1) * unit)
        found[key] = ink
        return ink
    }
}
