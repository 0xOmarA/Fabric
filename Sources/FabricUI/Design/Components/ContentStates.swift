package import AppKit
internal import FabricStrings

/// A button a content state, banner or notice offers: its title and what it does.
@MainActor
package struct StateAction {
    /// The title.
    package let title: String
    /// Whether the action destroys something (its text takes `destructive`).
    package let isDestructive: Bool
    /// What pressing it does.
    package let perform: () -> Void

    /// Try Again, the inline error line's action (2.11, C69).
    package static func tryAgain(perform: @escaping () -> Void) -> StateAction {
        StateAction(title: L10n.designTryAgain(), perform: perform)
    }

    /// An action.
    package init(title: String, isDestructive: Bool = false, perform: @escaping () -> Void) {
        self.title = title
        self.isDestructive = isDestructive
        self.perform = perform
    }
}

/// A button whose action is a closure, for the states' actions.
@MainActor
final class ClosureButtonTarget: NSObject {
    /// The action.
    private let perform: () -> Void

    /// A target running `perform`.
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
    }

    /// Runs the action.
    @objc func run(_ sender: Any?) {
        perform()
    }
}

/// A label for a state's text, wrapping within `width` and not selectable.
@MainActor
func stateLabel(_ text: String, role: TextRole, colour: PaintRole, appearance: DesignAppearance, lines: Int = 0, alignment: NSTextAlignment = .center) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    var attributes = FabricFont.attributes(role)
    attributes[.foregroundColor] = FabricColor.resolved(colour, in: appearance).color
    let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    paragraph.alignment = alignment
    attributes[.paragraphStyle] = paragraph
    label.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
    label.alignment = alignment
    label.maximumNumberOfLines = lines
    label.isSelectable = false
    label.lineBreakMode = .byWordWrapping
    return label
}

/// A system push button for a state (C38: never glass).
@MainActor
func statePushButton(_ action: StateAction, size: NSControl.ControlSize, appearance: DesignAppearance, targets: inout [ClosureButtonTarget]) -> NSButton {
    let target = ClosureButtonTarget(action.perform)
    targets.append(target)
    let button = NSButton(title: action.title, target: target, action: #selector(ClosureButtonTarget.run(_:)))
    button.bezelStyle = .push
    button.controlSize = size
    if action.isDestructive {
        button.attributedTitle = NSAttributedString(
            string: action.title, attributes: [.foregroundColor: FabricColor.resolved(.destructive, in: appearance).color])
    }
    button.sizeToFit()
    return button
}

/// The card text state of C38 ("No Conversation Selected", "No Threads", search's "No Results"): centred in the space it
/// replaces, the title in 17 pt Bold `metaText`, 8 pt, the body in 13/18 pt `metaText` (two lines, 360 pt wide at
/// most), 16 pt, at most two small push buttons side by side. Text only: no symbol, no illustration.
package final class TextStateView: NSView {
    /// The title, when the state has one.
    package let titleLabel: NSTextField?
    /// The body.
    package let bodyLabel: NSTextField?
    /// The buttons, at most two.
    package let buttons: [NSButton]
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// A state with a title, an optional body and at most two actions; a surface that gives one sentence passes it as
    /// the body alone.
    package init(title: String?, body: String?, actions: [StateAction] = [], appearance: DesignAppearance) {
        titleLabel = title.map { stateLabel($0, role: .emptyTitle, colour: .fixed(.metaText), appearance: appearance, lines: 1) }
        bodyLabel = body.map { stateLabel($0, role: .emptyBody, colour: .fixed(.metaText), appearance: appearance, lines: 2) }
        var targets: [ClosureButtonTarget] = []
        buttons = actions.prefix(2).map { statePushButton($0, size: .small, appearance: appearance, targets: &targets) }
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 480, height: 200))
        for view in [titleLabel, bodyLabel].compactMap({ $0 }) + buttons {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([title, body].compactMap { $0 }.joined(separator: ", "))
    }

    /// States are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The body's widest measure.
    package static let maximumWidth: CGFloat = 360

    /// Centres the stack in the bounds.
    override package func layout() {
        super.layout()
        let width = min(Self.maximumWidth, bounds.width - 32)
        var parts: [(view: NSView, size: CGSize, gap: CGFloat)] = []
        if let titleLabel {
            parts.append((titleLabel, titleLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)), 0))
        }
        if let bodyLabel {
            parts.append((bodyLabel, bodyLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)), titleLabel == nil ? 0 : 8))
        }
        let buttonsWidth = buttons.map(\.frame.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8
        let buttonsHeight = buttons.map(\.frame.height).max() ?? 0
        let total = parts.map { $0.size.height + $0.gap }.reduce(0, +) + (buttons.isEmpty ? 0 : 16 + buttonsHeight)
        var y = ((bounds.height - total) / 2).rounded()
        for part in parts {
            y += part.gap
            part.view.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: y, width: width, height: part.size.height.rounded(.up))
            y += part.size.height.rounded(.up)
        }
        if !buttons.isEmpty {
            y += 16
            var x = ((bounds.width - buttonsWidth) / 2).rounded()
            for button in buttons {
                button.frame.origin = CGPoint(x: x, y: y)
                x += button.frame.width + 8
            }
        }
    }
}

/// The list state of C38, on the pane: the short form is one 13 pt `listMeta` line; the full form a 28 pt symbol in
/// `listMeta`, 10 pt, the title in 15 pt Bold `listTextUnread`, 6 pt, the body in 12.5/17 pt `listMeta`, 12 pt, then
/// small push buttons one per line. Top-aligned 24 pt under the list header, 24 pt from each side. No padlock.
package final class ListStateView: NSView {
    /// The views from top to bottom.
    private let stack: [(view: NSView, gap: CGFloat)]
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// The short form: one line.
    package init(line: String, appearance: DesignAppearance) {
        stack = [(stateLabel(line, role: .listEmptyLine, colour: .theme(.listMeta), appearance: appearance, lines: 1), 0)]
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: 120))
        configure(label: line)
    }

    /// The full form.
    package init(symbol: SymbolName, title: String, body: String, actions: [StateAction] = [], appearance: DesignAppearance) {
        let image = NSImageView(image: FabricSymbol.image(SymbolUse(symbol, MetricToken.listEmptySymbol.numbers[0])) ?? NSImage())
        image.contentTintColor = FabricColor.resolved(.listMeta, in: appearance).color
        image.setAccessibilityElement(false)
        var targets: [ClosureButtonTarget] = []
        var parts: [(view: NSView, gap: CGFloat)] = [
            (image, 0), (stateLabel(title, role: .listEmptyTitle, colour: .theme(.listTextUnread), appearance: appearance, lines: 1), 10),
            (stateLabel(body, role: .listEmptyBody, colour: .theme(.listMeta), appearance: appearance), 6),
        ]
        for (index, action) in actions.enumerated() {
            parts.append((statePushButton(action, size: .small, appearance: appearance, targets: &targets), index == 0 ? 12 : 8))
        }
        stack = parts
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: 260))
        configure(label: title + ", " + body)
    }

    /// States are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Adds the views and the group's label.
    private func configure(label: String) {
        for part in stack {
            addSubview(part.view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The state's insets: 24 pt under the header and from each side.
    package static let inset: CGFloat = 24

    /// Lays the stack out from the top, centred.
    override package func layout() {
        super.layout()
        let width = bounds.width - 2 * Self.inset
        var y = Self.inset
        for part in stack {
            y += part.gap
            let size = part.view is NSTextField
                ? part.view.fittingSize(width: width) : part.view.fittingSize
            part.view.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height
        }
    }
}

/// Sizing for the states' wrapping labels.
extension NSView {
    /// A wrapping label's size within `width`.
    @MainActor
    fileprivate func fittingSize(width: CGFloat) -> CGSize {
        guard let field = self as? NSTextField else {
            return fittingSize
        }
        let size = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: min(width, size.width.rounded(.up)), height: size.height.rounded(.up))
    }
}

/// The full-page state of C38, only for a locked account's conversation card and a store that cannot open [D33]:
/// centred, a 48 pt symbol in `metaText`, 16 pt, the headline in 22 pt Bold `bodyText`, 8 pt, one sentence in 14/20 pt
/// `metaText` (420 pt wide at most), 20 pt, one large push button tinted `primaryGreen` through `bezelColor` and at most
/// one untinted push button beside it. Neither is glass.
package final class FullPageStateView: NSView {
    /// What the page is for (`fullPageOnlyForLockedAndStoreFailure`).
    package let kind: FullPageKind
    /// The primary button.
    package let primary: NSButton
    /// The untinted second button.
    package let secondary: NSButton?
    /// The symbol, headline and sentence.
    private let parts: [(view: NSView, gap: CGFloat)]
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// A page of `kind`.
    package init(kind: FullPageKind, headline: String, sentence: String, primary primaryAction: StateAction, secondary secondaryAction: StateAction?, appearance: DesignAppearance) {
        self.kind = kind
        let image = NSImageView(image: FabricSymbol.image(SymbolUse(kind.symbol, MetricToken.fullPageSymbol.numbers[0])) ?? NSImage())
        image.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        image.setAccessibilityElement(false)
        var targets: [ClosureButtonTarget] = []
        primary = statePushButton(primaryAction, size: .large, appearance: appearance, targets: &targets)
        primary.bezelColor = FabricColor.resolved(.primaryGreen, in: appearance).color
        primary.keyEquivalent = "\r"
        secondary = secondaryAction.map { statePushButton($0, size: .large, appearance: appearance, targets: &targets) }
        parts = [
            (image, 0), (stateLabel(headline, role: .fullPageHeadline, colour: .fixed(.bodyText), appearance: appearance, lines: 2), 16),
            (stateLabel(sentence, role: .fullPageBody, colour: .fixed(.metaText), appearance: appearance, lines: 3), 8),
        ]
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        for part in parts {
            addSubview(part.view)
        }
        addSubview(primary)
        if let secondary {
            addSubview(secondary)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(headline + ", " + sentence)
    }

    /// States are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The sentence's widest measure.
    package static let maximumWidth: CGFloat = 420

    /// Centres the page.
    override package func layout() {
        super.layout()
        let width = min(Self.maximumWidth, bounds.width - 48)
        let sizes = parts.map { $0.view.fittingSize(width: width) }
        let buttonsHeight = max(primary.frame.height, secondary?.frame.height ?? 0)
        let total = zip(parts, sizes).map { $0.gap + $1.height }.reduce(0, +) + 20 + buttonsHeight
        var y = ((bounds.height - total) / 2).rounded()
        for (part, size) in zip(parts, sizes) {
            y += part.gap
            part.view.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height
        }
        y += 20
        let buttons = [secondary, primary].compactMap { $0 }
        let buttonsWidth = buttons.map(\.frame.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8
        var x = ((bounds.width - buttonsWidth) / 2).rounded()
        for button in buttons {
            button.frame.origin = CGPoint(x: x, y: y)
            x += button.frame.width + 8
        }
    }
}

/// The two uses of the full page (C38, [D33]); nothing else takes it.
nonisolated package enum FullPageKind: Sendable, Hashable, CaseIterable {
    /// A locked or suspended account.
    case lockedAccount
    /// The store that cannot open.
    case storeUnavailable

    /// The page's symbol (2.8).
    package var symbol: SymbolName {
        switch self {
        case .lockedAccount: .personCropCircleBadgeExclamationmark
        case .storeUnavailable: .externaldriveBadgeExclamationmark
        }
    }
}

/// Where a skeleton sits, which picks its role (C38).
nonisolated package enum SkeletonSurface: Sendable, Hashable, CaseIterable {
    /// A card: `skeleton`.
    case card
    /// The list pane: `listSkeleton`.
    case listPane
    /// The field: `railSkeleton`.
    case field

    /// The role.
    package var role: PaintRole {
        switch self {
        case .card: .fixed(.skeleton)
        case .listPane: .theme(.listSkeleton)
        case .field: .theme(.railSkeleton)
        }
    }
}

/// One shape of a skeleton.
nonisolated package enum SkeletonShape: Sendable, Hashable {
    /// A block: a rounded square at C28's radius for its side.
    case block(origin: CGPoint, side: CGFloat)
    /// A bar: 8 pt tall, radius 4.
    case bar(origin: CGPoint, width: CGFloat)

    /// The shape's frame.
    package var frame: CGRect {
        switch self {
        case .block(let origin, let side): CGRect(origin: origin, size: CGSize(width: side, height: side))
        case .bar(let origin, let width): CGRect(origin: origin, size: CGSize(width: width, height: MetricToken.skeleton.numbers[0]))
        }
    }

    /// The shape's radius.
    package var radius: CGFloat {
        switch self {
        case .block(_, let side): FabricMetric.avatarRadius(side: side)
        case .bar: FabricMetric[.skeletonBarRadius]
        }
    }
}

/// A skeleton (C38): blocks and bars from a shape list, static (no shimmer, no pulse, no animation of any kind), one
/// accessibility element labelled "Loading" with nothing inside it exposed. Surfaces give the shapes.
package final class SkeletonView: NSView {
    /// The shapes, in top-left coordinates.
    package let shapes: [SkeletonShape]
    /// The surface.
    package let surface: SkeletonSurface

    /// A skeleton of `shapes` on `surface`.
    package init(shapes: [SkeletonShape], surface: SkeletonSurface, label: String = L10n.designLoading(), frame: CGRect) {
        self.shapes = shapes
        self.surface = surface
        super.init(frame: frame)
        wantsLayer = true
        for shape in shapes {
            let layer = CALayer()
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
            self.layer?.addSublayer(layer)
            layer.frame = shape.frame
            layer.cornerRadius = shape.radius
            layer.cornerCurve = .continuous
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
        applyColours()
    }

    /// Skeletons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The shape layers, in order.
    package var shapeLayers: [CALayer] {
        layer?.sublayers ?? []
    }

    /// Fills every shape with the surface's role.
    private func applyColours() {
        let colour = FabricColor.resolved(surface.role, in: DesignAppearance(effectiveAppearance)).color.cgColor
        for layer in shapeLayers {
            layer.backgroundColor = colour
        }
    }

    /// The standard skeleton rows of a list or a transcript: a block and two bars per row, rows 10 pt apart.
    package static func rows(count: Int, block: CGFloat, width: CGFloat, leading: CGFloat = 16) -> [SkeletonShape] {
        let barGap = MetricToken.skeleton.numbers[1]
        var shapes: [SkeletonShape] = []
        var y: CGFloat = 0
        for _ in 0..<count {
            shapes.append(.block(origin: CGPoint(x: leading, y: y), side: block))
            let textX = leading + block + 12
            shapes.append(.bar(origin: CGPoint(x: textX, y: y + 2), width: max(0, (width - textX) * 0.4)))
            shapes.append(.bar(origin: CGPoint(x: textX, y: y + 2 + 8 + barGap), width: max(0, (width - textX) * 0.8)))
            y += block + barGap * 2
        }
        return shapes
    }
}
