package import AppKit
internal import FabricStrings

/// The right card's content (DESIGN.md 3.3.3, C30): the header slot at the top, Slack's side pane header (a 51 pt
/// title row with no rule under it, its title level with the conversation's), the body (a thread [S9] or a person's
/// profile [S13] once W14.6 and W14.8 fill it; until then whatever the window shows there), and the composer slot at
/// the bottom (a thread's composer).
///
/// Until a package fills the header slot the card shows its own header (`SideCardHeaderView`): the title and the
/// close button, as Slack's side panel heads a thread.
///
/// ```swift
/// let side = SideCardController(body: inspector)
/// side.header.show(title: "Thread")
/// side.slots.fill(.header, with: threadHeader)
/// ```
package final class SideCardController: NSViewController {
    /// What the card shows under its header.
    package let body: NSViewController
    /// The card's own header, shown while the header slot is empty.
    package let header = SideCardHeaderView()
    /// The slots later packages fill.
    package private(set) lazy var slots = SideCardSlots(card: self)

    /// A card over `body`.
    package init(body: NSViewController) {
        self.body = body
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A clear, flipped container with the header and the body in it.
    override package func loadView() {
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        addChild(body)
        container.addSubview(body.view)
        container.addSubview(header)
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        view = container
    }

    /// The header on top (the slot's or the card's own), the composer at the foot and the body between. The header is
    /// the conversation header's title row, as Slack's side headers are, unless the slot's controller asks for its own
    /// height in its `preferredContentSize`.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let filledHeader = slots.controller(in: .header)
        // A filled header may ask for its own height (the profile panel's is Slack's pane title row).
        let asked = filledHeader?.preferredContentSize.height ?? 0
        let headerHeight = asked > 0 ? asked : ConversationHeaderView.titleOnlyHeight
        header.isHidden = filledHeader != nil
        let headerFrame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        if let filledHeader {
            filledHeader.view.frame = headerFrame
        } else {
            header.frame = headerFrame
        }
        var bottom = bounds.height
        if let composer = slots.controller(in: .composer) {
            let height = composer.view.fittingSize.height
            bottom -= height
            composer.view.frame = CGRect(x: 0, y: bottom, width: bounds.width, height: height)
        }
        body.view.frame = CGRect(x: 0, y: headerHeight, width: bounds.width, height: max(bottom - headerHeight, 0))
        view.setAccessibilityLabel(header.title)
    }

    /// Escape with focus in the card closes it, as its close button does (3.3.6); a view inside that uses Escape
    /// itself (a search field clearing its text) takes it first.
    override package func cancelOperation(_ sender: Any?) {
        header.onClose()
    }

    /// Adds a slot's controller and its view.
    fileprivate func install(_ controller: NSViewController) {
        addChild(controller)
        view.addSubview(controller.view)
        view.needsLayout = true
    }

    /// Removes a slot's controller and its view.
    fileprivate func uninstall(_ controller: NSViewController) {
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        view.needsLayout = true
    }
}

/// The places of the right card that packages fill without editing the shell (DESIGN.md 3.3.3): W14.6 for threads,
/// W14.8 for profiles.
///
/// ```swift
/// slots.fill(.composer, with: threadComposer)
/// slots.clear(.header)
/// ```
@MainActor
package final class SideCardSlots {
    /// The card the slots belong to.
    private unowned let card: SideCardController
    /// What each slot holds.
    private var filled: [SideCardSlot: NSViewController] = [:]

    /// The slots of `card`.
    package init(card: SideCardController) {
        self.card = card
    }

    /// What `slot` holds, if anything.
    package func controller(in slot: SideCardSlot) -> NSViewController? {
        filled[slot]
    }

    /// Puts `controller` in `slot`, replacing what it held.
    package func fill(_ slot: SideCardSlot, with controller: NSViewController) {
        clear(slot)
        filled[slot] = controller
        card.install(controller)
    }

    /// Empties `slot`.
    package func clear(_ slot: SideCardSlot) {
        guard let controller = filled.removeValue(forKey: slot) else {
            return
        }
        card.uninstall(controller)
    }
}

/// A slot of the right card.
nonisolated package enum SideCardSlot: Sendable, Hashable, CaseIterable {
    /// The header: Slack's side pane title row.
    case header
    /// The composer at the card's foot (a thread's).
    case composer
}

/// The right card's own header (DESIGN.md 3.3.3, Slack's side panel): a 51 pt title row with no rule under it, as
/// Slack's (threads/002, /006, /009), the title in 18 pt Black `nameText` at the header's leading inset and centred where the conversation's title is, and
/// a plain close button whose glyph is centred 25 pt from the trailing edge, as Slack's bare ×. Not glass. Escape
/// closes the card as the button does (3.3.6).
///
/// ```swift
/// header.show(title: "Thread")
/// header.onClose = { split.showRightCard(false) }
/// ```
package final class SideCardHeaderView: NSView {
    /// The title shown.
    package private(set) var title = ""
    /// Called when the close button is pressed.
    package var onClose: () -> Void = {}
    /// The title.
    private let titleField = NSTextField(labelWithString: "")
    /// The close button.
    package let close = KeyStopButton()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: ConversationHeaderView.titleOnlyHeight))
        identifier = ShellIdentifier.sideCardHeader
        wantsLayer = true
        titleField.font = FabricFont.font(.headerTitle)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.setVoiceOverHeading()
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.title = ""
        close.image = FabricSymbol.image(SymbolUse(.xmark, 16))
        close.toolTip = L10n.sideCardClose()
        close.setVoiceOverLabel(L10n.sideCardClose())
        close.target = self
        close.action = #selector(closeClicked(_:))
        for view in [titleField, close] {
            addSubview(view)
        }
        refreshColours()
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as the conversation header's.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `title`.
    package func show(title: String) {
        self.title = title
        titleField.stringValue = title
        setAccessibilityLabel(title)
        needsLayout = true
    }

    /// Places the parts by the conversation header's insets and title row.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let row = ConversationHeaderView.titleRow
        let leading = FabricMetric[.headerLeading]
        let side = ConversationHeaderView.buttonSide
        close.frame = CGRect(x: width - FabricMetric[.headerTrailing] - side, y: ((row - side) / 2).rounded(), width: side, height: side)
        titleField.sizeToFit()
        let titleWidth = min(titleField.frame.width, max(close.frame.minX - 8 - leading, 0))
        titleField.frame = CGRect(x: leading, y: ((row - titleField.frame.height) / 2).rounded(), width: titleWidth, height: titleField.frame.height)
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// Every colour in the header's appearance, resolved now.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleField.textColor = FabricColor.color(.nameText)
            close.contentTintColor = FabricColor.color(.headerGlyph)
        }
    }

    /// The close button was pressed.
    @objc private func closeClicked(_ sender: NSButton) {
        onClose()
    }
}
