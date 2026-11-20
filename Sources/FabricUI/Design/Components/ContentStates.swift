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

/// A label for a state's text, wrapping within `width` and not selectable. Its colour is the role's dynamic colour at
/// `appearance`'s contrast, so the text resolves where it draws and again after an appearance change (3.0
/// `rolesResolveAtDrawTime`).
@MainActor
func stateLabel(_ text: String, role: TextRole, colour: PaintRole, appearance: DesignAppearance, lines: Int = 0, alignment: NSTextAlignment = .center) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.attributedStringValue = stateText(text, role: role, colour: colour, appearance: appearance, alignment: alignment)
    label.alignment = alignment
    label.maximumNumberOfLines = lines
    label.isSelectable = false
    label.lineBreakMode = .byWordWrapping
    return label
}

/// The host's fonts, colours and paragraph attributes for a state sentence.
@MainActor
func stateText(_ text: String, role: TextRole, colour: PaintRole, appearance: DesignAppearance, alignment: NSTextAlignment) -> NSAttributedString {
    var attributes = FabricFont.attributes(role)
    attributes[.foregroundColor] = FabricColor.color(colour, contrast: ContrastSetting(appearance))
    let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    paragraph.alignment = alignment
    attributes[.paragraphStyle] = paragraph
    return NSAttributedString(string: text, attributes: attributes)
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
            string: action.title, attributes: [.foregroundColor: FabricColor.color(.fixed(.destructive), contrast: ContrastSetting(appearance))])
    }
    button.sizeToFit()
    return button
}

/// The card text state of C38 ("No Conversation Selected", search's "No Results"): centred in the space it
/// replaces, the title in 17 pt Bold `metaText`, 8 pt, the body in 13/18 pt `metaText` (two lines, 360 pt wide at
/// most), 16 pt, at most two small push buttons side by side. Text only: no symbol, no illustration.
package final class TextStateView: NSView {
    /// The title, when the state has one.
    package let titleLabel: NSTextField?
    /// The body.
    package let bodyLabel: NSTextField?
    /// The buttons, at most two.
    package let buttons: [NSButton]
    /// Where the stack sits in the space: centred, or with its middle 26% of the way down, as Slack's empty Pins tab
    /// places its words (`states/071`).
    package var placement = Placement.centred {
        didSet { needsLayout = true }
    }
    /// Where a text state's stack sits.
    package enum Placement: Sendable, Equatable {
        /// In the middle of the space (C38's default).
        case centred
        /// Its middle 26% of the way down the space, as Slack's empty Pins tab (`states/071`).
        case highOnTheField
    }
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
        var y: CGFloat =
            switch placement {
            case .centred: ((bounds.height - total) / 2).rounded()
            case .highOnTheField: max((bounds.height * 0.26 - total / 2).rounded(), 16)
            }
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

/// The card state of C38 that follows a Slack reference with an emoji (the Threads tab's empty state, `threads/040`):
/// centred in the space it replaces, one emoji at 28 pt, 12 pt, one line in 17 pt Bold `metaText` (two lines, 360 pt
/// wide at most). No button. The emoji is decoration: VoiceOver reads the line alone.
package final class EmojiStateView: NSView {
    /// The emoji, hidden from accessibility.
    package let emojiLabel: NSTextField
    /// The line.
    package let lineLabel: NSTextField

    /// A state of `emoji` over `line`.
    package init(emoji: String, line: String, appearance: DesignAppearance) {
        let emojiField = NSTextField(labelWithString: emoji)
        emojiField.font = FabricFont.font(size: Self.emojiSize, weight: .regular, design: .standard)
        emojiField.alignment = .center
        emojiField.hideFromVoiceOver(because: .readByItsCard)
        emojiLabel = emojiField
        lineLabel = stateLabel(line, role: .emptyTitle, colour: .fixed(.metaText), appearance: appearance, lines: 2)
        super.init(frame: CGRect(x: 0, y: 0, width: 480, height: 200))
        addSubview(emojiLabel)
        addSubview(lineLabel)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(line)
    }

    /// States are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The emoji's size.
    package static let emojiSize: CGFloat = 28
    /// The space between the emoji and the line.
    package static let gap: CGFloat = 12

    /// Centres the emoji and the line in the bounds.
    override package func layout() {
        super.layout()
        let width = min(TextStateView.maximumWidth, bounds.width - 32)
        let fits = CGSize(width: width, height: .greatestFiniteMagnitude)
        let emoji = emojiLabel.sizeThatFits(fits)
        let line = lineLabel.sizeThatFits(fits)
        let total = emoji.height.rounded(.up) + Self.gap + line.height.rounded(.up)
        let x = ((bounds.width - width) / 2).rounded()
        var y = ((bounds.height - total) / 2).rounded()
        emojiLabel.frame = CGRect(x: x, y: y, width: width, height: emoji.height.rounded(.up))
        y += emoji.height.rounded(.up) + Self.gap
        lineLabel.frame = CGRect(x: x, y: y, width: width, height: line.height.rounded(.up))
    }
}

/// The list state of C38, on the pane: the short form is one 13 pt `listMeta` line; the full form a 28 pt symbol in
/// `listMeta`, 10 pt, the title in 15 pt Bold `listTextUnread`, 6 pt, the body in 12.5/17 pt `listMeta`, 12 pt, then
/// small push buttons one per line in C32's tone appearance (`PaneTone`: Dark Aqua on the dark pane, in light as well).
/// Top-aligned 24 pt under the list header, 24 pt from each side. No padlock.
package final class ListStateView: NSView {
    /// The full form's symbol, nil for the short form: 2.8's encryption rule reads it (no state shows `lock`).
    package let symbol: SymbolName?
    /// The views from top to bottom.
    private let stack: [(view: NSView, gap: CGFloat)]
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// The short form: one line.
    package init(line: String, appearance: DesignAppearance) {
        symbol = nil
        stack = [(stateLabel(line, role: .listEmptyLine, colour: .theme(.listMeta), appearance: appearance, lines: 1), 0)]
        super.init(frame: CGRect(x: 0, y: 0, width: 260, height: 120))
        configure(label: line)
    }

    /// The full form.
    package init(symbol: SymbolName, title: String, body: String, actions: [StateAction] = [], appearance: DesignAppearance) {
        self.symbol = symbol
        let image = NSImageView(image: FabricSymbol.image(SymbolUse(symbol, MetricToken.listEmptySymbol.numbers[0])) ?? NSImage())
        image.contentTintColor = FabricColor.color(.theme(.listMeta), contrast: ContrastSetting(appearance))
        image.hideFromVoiceOver()
        var targets: [ClosureButtonTarget] = []
        var parts: [(view: NSView, gap: CGFloat)] = [
            (image, 0), (stateLabel(title, role: .listEmptyTitle, colour: .theme(.listTextUnread), appearance: appearance, lines: 1), 10),
            (stateLabel(body, role: .listEmptyBody, colour: .theme(.listMeta), appearance: appearance), 6),
        ]
        let tone = PaneTone.listPane(in: appearance)
        for (index, action) in actions.enumerated() {
            let button = statePushButton(action, size: .small, appearance: tone.controlDesignAppearance(contrast: appearance), targets: &targets)
            button.appearance = tone.controlAppearance(contrast: appearance)
            parts.append((button, index == 0 ? 12 : 8))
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

    /// The state's buttons, top to bottom.
    package var buttons: [NSButton] {
        stack.compactMap { $0.view as? NSButton }
    }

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
/// `metaText` (420 pt wide at most), 20 pt, then the page's actions: one large push button tinted `primaryGreen`
/// through `bezelColor` and at most one untinted push button beside it, or none. Neither is glass. The two uses build
/// it through `lockedAccount(server:userID:reason:contactSupport:appearance:)` and
/// `storeCannotOpen(sentence:actions:appearance:)`, which hold 3.20.6's and 3.31.1's words.
///
/// The page follows light and dark and Increase Contrast while it is up: its colours are the roles' dynamic colours,
/// resolved where they draw, at `contrast`, which the window sets again when the display options change; an appearance
/// change applies them again and redraws the page.
///
/// ```swift
/// let page = FullPageStateView.lockedAccount(server: "example.org", userID: "@you:example.org", reason: nil,
///     contactSupport: nil, appearance: .light)
/// ```
package final class FullPageStateView: NSView {
    /// What the page is for (`fullPageOnlyForLockedAndStoreFailure`).
    package let kind: FullPageKind
    /// The tinted primary button, when the page has an action.
    package let primary: TintedPushButton?
    /// The untinted second button.
    package let secondary: NSButton?
    /// The headline.
    package let headlineLabel: NSTextField
    /// The sentence and, on a locked page whose error carries one, the server's reason under it.
    package let sentenceLabels: [NSTextField]
    /// The symbol, headline and sentences.
    private let parts: [(view: NSView, gap: CGFloat)]
    /// The symbol.
    private let symbol: NSImageView
    /// The destructive untinted button's title, which takes `destructive` (none for any other).
    private let destructiveTitle: String?
    /// Keeps the buttons' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// The contrast the page's colours take: Increase Contrast's values when `increased`. Setting another applies it to
    /// the symbol, the text and the buttons at once.
    package var contrast: ContrastSetting {
        didSet {
            if contrast != oldValue {
                applyColours()
            }
        }
    }

    /// The conversation card of a locked account (3.20.6): "Your Account Is Locked", the sentence naming the server
    /// and the account, the server's reason as "example.org says: “…”" when the error carries one, and Contact Server
    /// Support… as the one tinted button only when the account's support document lists a contact or a page
    /// (`supportOffer` `offered`); for `unknown` and `absent` the page has no button. Never Sign In Again: signing in
    /// cannot lift a lock (ES 1.4.5).
    package static func lockedAccount(
        server: String, userID: String, reason: String?, contactSupport: (() -> Void)?, appearance: DesignAppearance
    ) -> FullPageStateView {
        FullPageStateView(
            kind: .lockedAccount, headline: L10n.designLockedHeadline(),
            sentences: [L10n.designLockedSentence(server: server, userID: userID)] + [reason.map { L10n.designLockedReason(server: server, reason: $0) }].compactMap { $0 },
            actions: contactSupport.map { FullPageActions.primary(StateAction(title: L10n.designContactServerSupport(), perform: $0)) } ?? .none,
            appearance: appearance)
    }

    /// The whole window's page when an account's store cannot open (3.31.1): "Fabric Can't Read This Account" for
    /// every `StorageHealth` case, with the sentence and the actions `BannerCopy` gives that case, the first tinted.
    package static func storeCannotOpen(sentence: String, actions: FullPageActions, appearance: DesignAppearance) -> FullPageStateView {
        FullPageStateView(kind: .storeUnavailable, headline: L10n.designStoreHeadline(), sentences: [sentence], actions: actions, appearance: appearance)
    }

    /// A page of `kind`; the two factories above give each kind its words.
    private init(kind: FullPageKind, headline: String, sentences: [String], actions: FullPageActions, appearance: DesignAppearance) {
        self.kind = kind
        contrast = ContrastSetting(appearance)
        let image = NSImageView(image: FabricSymbol.image(SymbolUse(kind.symbol, MetricToken.fullPageSymbol.numbers[0])) ?? NSImage())
        image.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: ContrastSetting(appearance))
        image.hideFromVoiceOver()
        symbol = image
        var targets: [ClosureButtonTarget] = []
        func tinted(_ action: StateAction) -> TintedPushButton {
            let target = ClosureButtonTarget(action.perform)
            targets.append(target)
            let button = TintedPushButton(title: action.title, size: .large, bezelRole: .primaryGreen, contrast: ContrastSetting(appearance))
            button.target = target
            button.action = #selector(ClosureButtonTarget.run(_:))
            button.keyEquivalent = "\r"
            return button
        }
        switch actions {
        case .none:
            primary = nil
            secondary = nil
            destructiveTitle = nil
        case .primary(let action):
            primary = tinted(action)
            secondary = nil
            destructiveTitle = nil
        case .primaryAndSecondary(let first, let second):
            primary = tinted(first)
            secondary = statePushButton(second, size: .large, appearance: appearance, targets: &targets)
            destructiveTitle = second.isDestructive ? second.title : nil
        }
        headlineLabel = stateLabel(headline, role: .fullPageHeadline, colour: .fixed(.bodyText), appearance: appearance, lines: 2)
        sentenceLabels = sentences.map { stateLabel($0, role: .fullPageBody, colour: .fixed(.metaText), appearance: appearance, lines: 3) }
        parts = [(image, 0), (headlineLabel, 16)] + sentenceLabels.map { ($0, 8) }
        self.targets = targets
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        for part in parts {
            addSubview(part.view)
        }
        for button in [secondary, primary].compactMap({ $0 }) {
            addSubview(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(([headline] + sentences).joined(separator: ", "))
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

    /// The buttons from leading to trailing: the untinted one, then the tinted one.
    package var buttons: [NSButton] {
        [secondary, primary].compactMap { $0 }
    }

    /// The appearance changed (light and dark, or the system's Increase Contrast): the colours apply again and the page
    /// redraws in it.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Gives the symbol, the headline, the sentences and the buttons their roles' colours at `contrast`.
    private func applyColours() {
        symbol.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: contrast)
        recolour(headlineLabel, .fixed(.bodyText))
        for label in sentenceLabels {
            recolour(label, .fixed(.metaText))
        }
        primary?.contrast = contrast
        if let secondary, let destructiveTitle {
            secondary.attributedTitle = NSAttributedString(
                string: destructiveTitle, attributes: [.foregroundColor: FabricColor.color(.fixed(.destructive), contrast: contrast)])
        }
        for view in [self as NSView] + parts.map(\.view) + buttons {
            view.needsDisplay = true
        }
    }

    /// Gives `label`'s text the colour of `role` at `contrast`, keeping its font and paragraph.
    private func recolour(_ label: NSTextField, _ role: PaintRole) {
        let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
        text.addAttribute(.foregroundColor, value: FabricColor.color(role, contrast: contrast), range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
    }

    /// Centres the page.
    override package func layout() {
        super.layout()
        let width = min(Self.maximumWidth, bounds.width - 48)
        let sizes = parts.map { $0.view.fittingSize(width: width) }
        let buttons = buttons
        let buttonsHeight = buttons.map(\.frame.height).max() ?? 0
        let total = zip(parts, sizes).map { $0.gap + $1.height }.reduce(0, +) + (buttons.isEmpty ? 0 : 20 + buttonsHeight)
        var y = ((bounds.height - total) / 2).rounded()
        for (part, size) in zip(parts, sizes) {
            y += part.gap
            part.view.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
            y += size.height
        }
        y += 20
        let buttonsWidth = buttons.map(\.frame.width).reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 8
        var x = ((bounds.width - buttonsWidth) / 2).rounded()
        for button in buttons {
            button.frame.origin = CGPoint(x: x, y: y)
            x += button.frame.width + 8
        }
    }
}

/// The actions a full page offers (C38): none, one tinted push button, or the tinted one with one untinted push button
/// beside it. A second button never comes without the first.
@MainActor
package enum FullPageActions {
    /// No button (a locked account whose server offers no support contact).
    case none
    /// One push button tinted `primaryGreen`.
    case primary(StateAction)
    /// The tinted button and one untinted push button beside it.
    case primaryAndSecondary(StateAction, StateAction)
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
    /// A space tile of the rail: C31's 36 pt tile at its own radius of 10, which is not C28's radius for 36 pt, so the
    /// skeleton has the shape of the tile it stands for (3.5.10).
    case railTile(origin: CGPoint)

    /// The shape's frame.
    package var frame: CGRect {
        switch self {
        case .block(let origin, let side): CGRect(origin: origin, size: CGSize(width: side, height: side))
        case .railTile(let origin):
            CGRect(origin: origin, size: CGSize(width: MetricToken.railSpaceTile.numbers[0], height: MetricToken.railSpaceTile.numbers[0]))
        case .bar(let origin, let width): CGRect(origin: origin, size: CGSize(width: width, height: MetricToken.skeleton.numbers[0]))
        }
    }

    /// The shape's radius.
    package var radius: CGFloat {
        switch self {
        case .block(_, let side): FabricMetric.avatarRadius(side: side)
        case .bar: FabricMetric[.skeletonBarRadius]
        case .railTile: MetricToken.railSpaceTileRadius.numbers[0]
        }
    }
}

/// How a skeleton's shapes fade down the area it fills (3.31.2).
nonisolated package enum SkeletonFade: Sendable, Hashable, CaseIterable {
    /// Every shape at the role's full value: the list rows, the space tiles and the cards of search and the details
    /// sheet.
    case none
    /// The transcript's rows fade toward the bottom (`states/077`): a shape's opacity falls in a straight line from 1
    /// at the top of the area to `towardBottomFloor` at its bottom, by the shape's top edge.
    case towardBottom

    /// The opacity at the bottom of a fading area.
    package static let towardBottomFloor: Float = 0.25

    /// The opacity of a shape whose top is `top` points down an area `height` tall.
    package func opacity(top: CGFloat, height: CGFloat) -> Float {
        switch self {
        case .none:
            return 1
        case .towardBottom:
            guard height > 0 else {
                return 1
            }
            let fraction = Float(min(max(top / height, 0), 1))
            return 1 - (1 - Self.towardBottomFloor) * fraction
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
    /// How the shapes fade down the view.
    package let fade: SkeletonFade
    /// The display options' contrast: the surface's role takes its increased-contrast value under Increase Contrast
    /// (`skeleton` 10 percent, `listSkeleton` 12, `railSkeleton` 24 and 16; 2.9.9).
    package let contrast: ContrastSetting

    /// A skeleton of `shapes` on `surface`.
    package init(
        shapes: [SkeletonShape], surface: SkeletonSurface, fade: SkeletonFade = .none, contrast: ContrastSetting = .standard, label: String = L10n.designLoading(),
        frame: CGRect
    ) {
        self.shapes = shapes
        self.surface = surface
        self.fade = fade
        self.contrast = contrast
        super.init(frame: frame)
        wantsLayer = true
        for shape in shapes {
            let layer = CALayer()
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
            self.layer?.addSublayer(layer)
            layer.frame = shape.frame
            layer.cornerRadius = shape.radius
            layer.cornerCurve = .continuous
            layer.opacity = fade.opacity(top: shape.frame.minY, height: frame.height)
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

    /// Fills every shape with the surface's role in the current appearance and contrast.
    private func applyColours() {
        let colour = FabricColor.resolved(surface.role, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor
        for layer in shapeLayers {
            layer.backgroundColor = colour
        }
    }

    /// The list pane's skeleton (3.31.2, C34's skeleton row): `count` compact rows (eight while the first sync runs) on
    /// the row pitch of `size`, each a block of the person avatar's side (20 pt at the default size, radius 5) centred
    /// in the glyph column and one 8 pt bar centred on the row from the name's leading edge (x 48), its width 42, 60,
    /// 45, 70 and 55 percent of the name column in turn. The name column runs to the trailing slot's end, 16 pt inside
    /// the pane's trailing edge, so the bars follow the pane's width as the names do.
    package static func listRows(paneWidth: CGFloat, size: ListSize = .medium, count: Int = 8) -> [SkeletonShape] {
        let pitch = FabricMetric.listRowPitch(size)
        let block = FabricMetric.listRowAvatar(size)
        let column = MetricToken.listGlyphColumn.numbers
        let blockX = ((column[0] + column[1] - block) / 2).rounded(.down)
        let nameX = column[1] + nameGap
        let nameWidth = max(0, paneWidth - nameX - MetricToken.listTrailingInset.numbers[0])
        let barHeight = MetricToken.skeleton.numbers[0]
        return (0..<max(0, count)).flatMap { row -> [SkeletonShape] in
            let top = CGFloat(row) * pitch
            let share = listBarShares[row % listBarShares.count]
            return [
                .block(origin: CGPoint(x: blockX, y: top + ((pitch - block) / 2).rounded(.down)), side: block),
                .bar(origin: CGPoint(x: nameX, y: top + ((pitch - barHeight) / 2).rounded(.down)), width: (nameWidth * share).rounded()),
            ]
        }
    }

    /// The rail's skeleton while the space hierarchy loads (3.5.10, 3.31.2): two 32 pt space tiles on the rail's 52 pt
    /// space pitch, from the top of the shape list.
    package static var railTiles: [SkeletonShape] {
        let pitch = MetricToken.railSpacePitch.numbers[0]
        return (0..<2).map { .railTile(origin: CGPoint(x: 0, y: CGFloat($0) * pitch)) }
    }

    /// The compact skeleton row's bar widths, as shares of the name column, repeating (C34).
    private static let listBarShares: [CGFloat] = [0.42, 0.60, 0.45, 0.70, 0.55]

    /// The glyph column's end to the name's leading edge (C34: the column ends at 40, the name starts at 48).
    private static let nameGap: CGFloat = 8

    /// The transcript's skeleton (3.31.2, 3.8.1, `states/077`): `count` rows, each a 32 pt block at C28's radius at the
    /// message margin (x 20) and 8 pt bars 10 pt apart from the text column (x 68, C40's: the margin, the 36 pt avatar
    /// column and 12 pt), three bars of 210, 420 and 560 pt on the even rows and two of 210 and 420 on the odd ones,
    /// rows 20 pt apart. The view draws it with `SkeletonFade.towardBottom`.
    package static func transcriptRows(count: Int) -> [SkeletonShape] {
        let bar = MetricToken.skeleton.numbers[0], barGap = MetricToken.skeleton.numbers[1]
        let margin = FabricMetric[.messageMargin]
        let textX = margin + transcriptAvatarColumn + FabricMetric[.avatarToText]
        var shapes: [SkeletonShape] = []
        var y: CGFloat = 0
        for row in 0..<max(0, count) {
            let widths = row.isMultiple(of: 2) ? transcriptBarWidths : Array(transcriptBarWidths.prefix(2))
            shapes.append(.block(origin: CGPoint(x: margin, y: y), side: transcriptBlock))
            for (index, width) in widths.enumerated() {
                shapes.append(.bar(origin: CGPoint(x: textX, y: y + CGFloat(index) * (bar + barGap)), width: width))
            }
            let barsHeight = CGFloat(widths.count) * bar + CGFloat(widths.count - 1) * barGap
            y += max(transcriptBlock, barsHeight) + transcriptRowGap
        }
        return shapes
    }

    /// The transcript skeleton's block side (3.31.2).
    package static let transcriptBlock: CGFloat = 32
    /// The transcript skeleton's bar widths, top to bottom (3.31.2: 210, 420 and 560 pt).
    package static let transcriptBarWidths: [CGFloat] = [210, 420, 560]
    /// The gap between transcript skeleton rows.
    package static let transcriptRowGap: CGFloat = 20
    /// C40's avatar column, which the text column follows whatever the block's side.
    private static let transcriptAvatarColumn: CGFloat = 36

    /// The height `transcriptRows(count:)` fills.
    package static func transcriptHeight(count: Int) -> CGFloat {
        transcriptRows(count: count).map(\.frame.maxY).max() ?? 0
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
