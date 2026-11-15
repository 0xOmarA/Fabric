package import AppKit

/// Carries out a banner's button: the app role opens the pane, asks for the permission or starts the sign-in
/// (ES 1.8.11, through PN's platform API for System Settings).
package protocol BannerActions {
    /// Carries out `button`.
    func perform(_ button: BannerButton)
}

/// The account's one tier-3 card [C37] in the conversation card's status slot (DESIGN.md 3.20.3): content, never glass,
/// 8 pt from the card's sides, 8 pt below the header's hairline (or the card's top with no conversation) and 8 pt above
/// the message list. It takes no height while no card shows.
///
/// ```swift
/// let host = HealthBannerView(actions: appActions)
/// host.show(HealthCard.of(.session(.softLoggedOut(.serverRequested)), wording: wording))
/// ```
package final class HealthBannerView: NSView {
    /// The card shown, if any.
    package private(set) var card: HealthCard?
    /// The card's view while a card shows.
    package private(set) var cardView: BannerCardView?
    /// Where the buttons lead.
    private let actions: any BannerActions
    /// Announces a new card's title once (3.20.7).
    private let poster: (any AccessibilityPosting)?
    /// Called when the user closes a dismissible card.
    package var dismissed: (HealthCard) -> Void = { _ in }
    /// Called when the card's height may have changed.
    package var heightChanged: () -> Void = {}

    /// The space around the card.
    package static let inset: CGFloat = 8

    /// An empty host whose cards act through `actions` and announce through `poster`.
    package init(actions: any BannerActions, poster: (any AccessibilityPosting)? = nil) {
        self.actions = actions
        self.poster = poster
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 0))
        setAccessibilityElement(false)
    }

    /// Hosts are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `card`, or nothing; the same card again changes nothing (no second announcement).
    package func show(_ card: HealthCard?) {
        guard card != self.card else {
            return
        }
        self.card = card
        cardView?.removeFromSuperview()
        cardView = card.map(makeView)
        if let cardView {
            addSubview(cardView)
        }
        needsLayout = true
        heightChanged()
    }

    /// The view of `card`.
    private func makeView(_ card: HealthCard) -> BannerCardView {
        let appearance = DesignAppearance(effectiveAppearance)
        let actions = actions
        let buttons = card.buttons.map { button in StateAction(title: BannerCopy.label(of: button)) { actions.perform(button) } }
        let close = card.dismissible ? StateAction(title: "Close") { [weak self] in self?.dismissed(card) } : nil
        let view = BannerCardView(
            kind: card.kind, text: BannerText(title: card.title, body: card.body, quote: card.quotes.isEmpty ? nil : card.quotes.joined(separator: "\n")),
            actions: buttons, close: close, contrast: ContrastSetting(appearance), appearance: appearance,
            announcement: poster.map { .onceWhenShown($0) } ?? .silent)
        view.toolTip = ([card.title, card.body] + card.quotes).joined(separator: " ")
        return view
    }

    /// The host's height at `width`: the card and 8 pt above and below it, or nothing.
    package func height(forWidth width: CGFloat) -> CGFloat {
        guard let cardView else {
            return 0
        }
        return Self.inset + cardView.height(forWidth: max(width - 2 * Self.inset, 0)) + Self.inset
    }

    /// The height at the current width.
    override package var fittingSize: NSSize {
        NSSize(width: bounds.width, height: height(forWidth: bounds.width))
    }

    /// The card fills the width less the insets.
    override package func layout() {
        super.layout()
        guard let cardView else {
            return
        }
        let width = max(bounds.width - 2 * Self.inset, 0)
        let height = cardView.height(forWidth: width)
        cardView.frame = CGRect(x: Self.inset, y: Self.inset, width: width, height: height)
        if abs(bounds.height - (height + 2 * Self.inset)) > 0.5 {
            heightChanged()
        }
    }
}

/// The status slot's controller: the conversation card lays its view out under the header at its fitting height.
package final class HealthCardController: NSViewController {
    /// The host.
    package let host: HealthBannerView

    /// A controller over `host`.
    package init(host: HealthBannerView) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The host is the view; a change of its height lays the conversation card out again.
    override package func loadView() {
        view = host
        host.heightChanged = { [weak self] in
            self?.parent?.view.needsLayout = true
        }
    }
}
