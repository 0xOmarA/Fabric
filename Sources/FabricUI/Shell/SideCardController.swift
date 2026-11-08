package import AppKit
internal import FabricStrings

/// The right card's content (DESIGN.md 3.3.3, C30): the 78 pt header slot at the top, so its hairline lines up with
/// the conversation header's, the body (a thread [S9] or a person's profile [S13] once W14.6 and W14.8 fill it; until
/// then whatever the window shows there), and the composer slot at the bottom (a thread's composer).
///
/// Until a package fills the header slot the card shows its own header (`SideCardHeaderView`): the title, the
/// subtitle and the close button, as Slack's side panel heads a thread.
///
/// ```swift
/// let side = SideCardController(body: inspector)
/// side.header.show(title: "Threads", subtitle: "Design Review")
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
    /// 78 pt, level with the conversation header's, unless the slot's controller asks for its own height in its
    /// `preferredContentSize` (the thread card's is Slack's title row only).
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let filledHeader = slots.controller(in: .header)
        let preferred = filledHeader?.preferredContentSize.height ?? 0
        let headerHeight = preferred > 0 ? preferred : ConversationHeaderView.height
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
    /// The 78 pt header, its foot level with the conversation header's.
    case header
    /// The composer at the card's foot (a thread's).
    case composer
}

/// The right card's own header (DESIGN.md 3.3.3, Slack's side panel): 78 pt like the conversation header [C35], the
/// title in its 44 pt title row (17 pt Bold `nameText` at the 14 pt leading inset) with the close button 12 pt from the
/// trailing edge, the subtitle in the 34 pt row under it (13 pt `metaText`), and the 1 pt `hairline` at its foot. Not
/// glass. Escape closes the card as the button does (3.3.6).
///
/// ```swift
/// header.show(title: "Threads", subtitle: "Design Review")
/// header.onClose = { split.showRightCard(false) }
/// ```
package final class SideCardHeaderView: NSView {
    /// The title shown.
    package private(set) var title = ""
    /// Called when the close button is pressed.
    package var onClose: () -> Void = {}
    /// The title.
    private let titleField = NSTextField(labelWithString: "")
    /// The subtitle.
    private let subtitleField = NSTextField(labelWithString: "")
    /// The close button.
    package let close = NSButton()
    /// The hairline.
    private let hairline = NSView()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: ConversationHeaderView.height))
        identifier = ShellIdentifier.sideCardHeader
        wantsLayer = true
        titleField.font = FabricFont.font(.headerTitle)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        subtitleField.font = FabricFont.font(.headerTopic)
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.maximumNumberOfLines = 1
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.title = ""
        close.image = FabricSymbol.image(SymbolUse(.xmark, 14.5))
        close.toolTip = L10n.sideCardClose()
        close.setAccessibilityLabel(L10n.sideCardClose())
        close.target = self
        close.action = #selector(closeClicked(_:))
        hairline.wantsLayer = true
        hairline.identifier = ShellIdentifier.headerHairline
        for view in [titleField, subtitleField, close, hairline] {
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

    /// Shows `title` and `subtitle` (none hides the second row's text).
    package func show(title: String, subtitle: String?) {
        self.title = title
        titleField.stringValue = title
        subtitleField.stringValue = subtitle ?? ""
        subtitleField.isHidden = subtitle == nil
        setAccessibilityLabel(title)
        needsLayout = true
    }

    /// Places the parts by the conversation header's insets and rows.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let row = ConversationHeaderView.titleRow
        let leading = FabricMetric[.headerLeading]
        let trailing = FabricMetric[.headerTrailing]
        close.frame = CGRect(x: width - trailing - 28, y: (row - 28) / 2, width: 28, height: 28)
        titleField.sizeToFit()
        let titleWidth = min(titleField.frame.width, max(close.frame.minX - 8 - leading, 0))
        titleField.frame = CGRect(x: leading, y: (row - titleField.frame.height) / 2, width: titleWidth, height: titleField.frame.height)
        subtitleField.sizeToFit()
        let second = ConversationHeaderView.height - row - 1
        subtitleField.frame = CGRect(
            x: leading, y: row + (second - subtitleField.frame.height) / 2, width: max(width - leading - trailing, 0), height: subtitleField.frame.height)
        hairline.frame = CGRect(x: 0, y: ConversationHeaderView.height - 1, width: width, height: 1)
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
            subtitleField.textColor = FabricColor.color(.metaText)
            close.contentTintColor = FabricColor.color(.metaText)
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
        }
    }

    /// The close button was pressed.
    @objc private func closeClicked(_ sender: NSButton) {
        onClose()
    }
}
