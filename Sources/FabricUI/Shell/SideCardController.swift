package import AppKit
package import FabricComponents
internal import FabricStrings

/// The right card's content (DESIGN.md 3.3.3, C30): the header slot at the top, Slack's side pane header (a 51 pt
/// title row with no rule under it, its title level with the conversation's), the body (a thread [S9] or a person's
/// profile [S13] once W14.6 and W14.8 fill it; until then whatever the window shows there), and the composer slot at
/// the bottom (a thread's composer).
///
/// Until a package fills the header slot the card shows its own header (`SideCardFrame.Header`): the title and the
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
    package let header = SideCardController.makeDefaultHeader()

    /// Resolves the card's heading and close button from the window's design tokens; the heading's words start where
    /// Slack's flexpane header pads them, less the label's own padding.
    package static func makeDefaultHeader() -> SideCardFrame.Header {
        let close = KeyStopButton()
        close.isBordered = false
        close.imagePosition = .imageOnly
        close.title = ""
        close.image = FabricSymbol.image(SymbolUse(.xmark, 16))
        close.toolTip = L10n.sideCardClose()
        close.setVoiceOverLabel(L10n.sideCardClose())
        let measure = SideCardFrame.Header.Measure(
            titleRow: ConversationHeaderView.titleRow,
            leading: ThreadHeaderTokens.leading - FabricMetric[.space2], trailing: FabricMetric[.headerTrailing],
            closeSide: ConversationHeaderView.buttonSide, gap: 8)
        let header = SideCardFrame.Header(close: close, font: FabricFont.font(.headerTitle), measure: measure) {
            (FabricColor.color(.bodyText), FabricColor.color(.headerGlyph))
        }
        header.frame = CGRect(x: 0, y: 0, width: 400, height: ConversationHeaderView.titleOnlyHeight)
        header.identifier = ShellIdentifier.sideCardHeader
        return header
    }

    /// One frame owns the placement of custom headers, the body and optional thread footer.
    private lazy var frame = SideCardFrame(content: body.view, defaultHeader: header, defaultHeaderHeight: ConversationHeaderView.titleOnlyHeight)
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

    /// Mounts the live content once in the shared frame.
    override package func loadView() {
        addChild(body)
        frame.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
        view = frame
    }

    /// Measures the active header before the frame lays out its body and footer.
    override package func viewWillLayout() {
        super.viewWillLayout()
        frame.headerHeight = slots.controller(in: .header)?.preferredContentSize.height ?? 0
        frame.setAccessibilityLabel(header.title)
    }

    /// Escape with focus in the card closes it, as its close button does (3.3.6); a view inside that uses Escape
    /// itself (a search field clearing its text) takes it first.
    override package func cancelOperation(_ sender: Any?) {
        header.onClose()
    }

    /// Adds a slot's controller and its view.
    fileprivate func install(_ controller: NSViewController, in slot: SideCardSlot) {
        _ = view
        addChild(controller)
        show(controller.view, in: slot)
    }

    /// Removes a slot's controller and its view.
    fileprivate func uninstall(_ controller: NSViewController, from slot: SideCardSlot) {
        show(nil, in: slot)
        controller.removeFromParent()
    }

    /// Uses the same frame when the visible profile or thread content changes.
    private func show(_ part: NSView?, in slot: SideCardSlot) {
        switch slot {
        case .header: frame.showHeader(part)
        case .composer: frame.showFooter(part)
        }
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
        card.install(controller, in: slot)
    }

    /// Empties `slot`.
    package func clear(_ slot: SideCardSlot) {
        guard let controller = filled.removeValue(forKey: slot) else {
            return
        }
        card.uninstall(controller, from: slot)
    }
}

/// A slot of the right card.
nonisolated package enum SideCardSlot: Sendable, Hashable, CaseIterable {
    /// The header: Slack's side pane title row.
    case header
    /// The composer at the card's foot (a thread's).
    case composer
}
