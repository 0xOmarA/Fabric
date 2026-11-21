package import AppKit
package import FabricComponents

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
package final class HealthBannerView: NoticeCardSlot {
    /// The card shown, if any.
    package private(set) var card: HealthCard?
    /// Where the buttons lead.
    private let actions: any BannerActions
    /// Announces a new card's title once (3.20.7).
    private let poster: (any AccessibilityPosting)?
    /// Called when the user closes a dismissible card.
    package var dismissed: (HealthCard) -> Void = { _ in }
    /// An empty host whose cards act through `actions` and announce through `poster`.
    package init(actions: any BannerActions, poster: (any AccessibilityPosting)? = nil) {
        self.actions = actions
        self.poster = poster
        super.init()
    }

    /// Hosts are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `card`, or nothing; the same card again changes nothing (no second announcement).
    package func show(_ card: HealthCard?) {
        guard card != self.card else {
            return
        }
        self.card = card
        setNotice(card.map(makeView))
    }

    /// The view of `card`.
    private func makeView(_ card: HealthCard) -> BannerCardView {
        let appearance = DesignAppearance(effectiveAppearance)
        let actions = actions
        let buttons = card.buttons.map { button in StateAction(title: BannerCopy.label(of: button)) { actions.perform(button) } }
        let close = card.dismissible ? StateAction(title: "Close") { [weak self] in self?.dismissed(card) } : nil
        let view = BannerCardView(
            kind: card.kind,
            text: BannerText(
                title: card.title, body: card.body, quote: card.quotes.isEmpty ? nil : card.quotes.joined(separator: "\n"),
                administrator: card.administrator, additionalNotices: card.additionalNotices),
            actions: buttons, close: close, contrast: ContrastSetting(appearance), appearance: appearance,
            announcement: poster.map { .onceWhenShown($0) } ?? .silent)
        view.toolTip = ([card.title, card.body] + card.quotes + [card.administrator, card.additionalNotices].compactMap { $0 }).joined(separator: " ")
        return view
    }
}
