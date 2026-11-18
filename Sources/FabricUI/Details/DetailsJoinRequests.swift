package import AppKit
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
    /// The same row with `answers`.
    package func answering(_ answers: DetailsRequestAnswers) -> DetailsMember {
        DetailsMember(
            id: id, name: name, avatar: avatar, photo: photo, isYou: isYou, isVerified: isVerified, presence: presence, status: status, role: role,
            answers: answers, unverifiedDevices: unverifiedDevices)
    }
}

/// Approve and Decline at the trailing end of an Asked to Join row, in the details' pill style (Slack's request row: an
/// outlined Decline, then Approve): each shown only when the row's answers offer it.
package final class DetailsRequestButtons: NSView {
    /// Decline.
    package let decline = DetailsPillButton(symbol: .xmark, title: L10n.detailsDeclineRequest())
    /// Approve.
    package let approve = DetailsPillButton(symbol: .checkmark, title: L10n.detailsApproveRequest())
    /// What a press does: true for Approve.
    var onAnswer: @MainActor (Bool) -> Void = { _ in }

    /// Both buttons hidden until a request's answers show them.
    init() {
        super.init(frame: .zero)
        for (button, selector) in [(decline, #selector(declinePressed)), (approve, #selector(approvePressed))] {
            button.target = self
            button.action = selector
            button.isHidden = true
            addSubview(button)
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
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

    /// Places the shown buttons ending at `trailing` in a row `rowHeight` tall; returns where the row's content before them
    /// may end.
    func place(trailing: CGFloat, rowHeight: CGFloat) -> CGFloat {
        guard !isHidden else {
            return trailing
        }
        var x = trailing
        var frames: [(NSView, CGRect)] = []
        for button in [approve, decline] where !button.isHidden {
            // The pill sizes itself by frame, not by constraints, so its `fittingSize` is zero.
            let size = CGSize(width: button.fittingWidth, height: button.size.height)
            x -= size.width
            frames.append((button, CGRect(x: x, y: 0, width: size.width, height: size.height)))
            x -= 8
        }
        let height = frames.map(\.1.height).max() ?? 0
        frame = CGRect(x: x + 8, y: ((rowHeight - height) / 2).rounded(), width: trailing - x - 8, height: height)
        for (view, rect) in frames {
            view.frame = rect.offsetBy(dx: -frame.minX, dy: 0)
        }
        return frame.minX - 12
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
