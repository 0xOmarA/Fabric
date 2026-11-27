package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricStore
package import FabricSync
internal import FabricStrings

/// The answers the user may give one person asking to join (the spec's knocking): Approve invites them, which needs the
/// room's `invite` level; Decline removes their request, which is a kick and needs the `kick` level above theirs. Each
/// is offered only where the room's rules allow it now, never shown disabled.
nonisolated package struct DetailsRequestAnswers: Sendable, Hashable {
    /// Approve is offered.
    package let approve: Bool
    /// Decline is offered.
    package let decline: Bool

    /// The answers from their parts.
    package init(approve: Bool, decline: Bool) {
        self.approve = approve
        self.decline = decline
    }

    /// No answer: every row but a request the user may answer.
    package static let none = DetailsRequestAnswers(approve: false, decline: false)

    /// The answers the room's rules `capabilities` allow on `person`'s request.
    package static func of(_ person: UserId, capabilities: RoomCapabilities) -> DetailsRequestAnswers {
        DetailsRequestAnswers(approve: capabilities.invite(.current(.knock)) == .allowed, decline: capabilities.kick(person) == .allowed)
    }
}

extension DetailsMember {
    /// The same row with `answers`, its aside kept.
    package func answering(_ answers: DetailsRequestAnswers) -> DetailsMember {
        var answered = DetailsMember(
            id: id, name: name, avatar: avatar, photo: photo, isYou: isYou, isVerified: isVerified, presence: presence, status: status, role: role,
            answers: answers, unverifiedDevices: unverifiedDevices, request: request)
        answered.aside = aside
        return answered
    }
}

/// Approve and Decline at the trailing end of an Asked to Join row, in the details' pill style (Slack's request row: an
/// outlined Decline, then Approve): each shown only when the row's answers offer it.
package final class DetailsRequestButtons: NSView {
    /// The shared component that fits the two choices.
    private let actions: MemberRequestActions
    /// Decline.
    package let decline: DetailsPillButton
    /// Approve.
    package let approve: DetailsPillButton
    /// What a press does: true for Approve.
    var onAnswer: @MainActor (Bool) -> Void = { _ in }

    /// Both buttons hidden until a request's answers show them.
    init() {
        let decline = DetailsPillButton(symbol: .xmark, title: L10n.detailsDeclineRequest(), size: .member)
        let approve = DetailsPillButton(symbol: .checkmark, title: L10n.detailsApproveRequest(), outlined: false, size: .member, primary: true)
        self.decline = decline
        self.approve = approve
        actions = MemberRequestActions(approve: .init(approve) { CGSize(width: approve.fittingWidth, height: approve.size.height) },
                                       decline: .init(decline) { CGSize(width: decline.fittingWidth, height: decline.size.height) })
        super.init(frame: .zero)
        addSubview(actions)
        for (button, selector) in [(decline, #selector(declinePressed)), (approve, #selector(approvePressed))] {
            button.target = self
            button.action = selector
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the buttons `answers` offers, labelled for VoiceOver with the person's `name`.
    func show(_ answers: DetailsRequestAnswers, name: String) {
        approve.isHidden = !answers.approve
        decline.isHidden = !answers.decline
        isHidden = !answers.approve && !answers.decline
        approve.setVoiceOverLabel(L10n.detailsApproveRequestOf(name: UserText(name)))
        decline.setVoiceOverLabel(L10n.detailsDeclineRequestOf(name: UserText(name)))
        needsLayout = true
    }

    /// Places the native actions before the caller's trailing slot.
    func place(trailing: CGFloat, rowHeight: CGFloat) -> CGFloat {
        guard !isHidden, let placed = actions.fit(trailing: trailing, rowHeight: rowHeight) else { return trailing }
        if frame != placed {
            frame = placed
        }
        let local = CGRect(origin: .zero, size: placed.size)
        if actions.frame != local {
            actions.frame = local
        }
        return placed.minX - DetailsMemberRowMetrics.gutter
    }

    /// Approve.
    @objc private func approvePressed() {
        onAnswer(true)
    }

    /// Decline.
    @objc private func declinePressed() {
        onAnswer(false)
    }
}
