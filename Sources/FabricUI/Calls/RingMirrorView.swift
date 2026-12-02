package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricVoIP

/// Binds the silent incoming-call card to an invitation and the room's available responses.
package final class RingMirrorView: RingInvitationCard {
    /// The measured footprint used by the panel.
    package static let size = RingInvitationMetrics.size
    /// The shared caller avatar.
    package let avatar = AvatarView(side: RingInvitationMetrics.avatarSide, surface: .card)
    /// The buttons indexed by their call commands.
    private let buttons: [CallControl: CallFlatButton]
    /// The invitation currently bound to this card.
    package private(set) var content: RingMirrorContent

    /// The full current caller name (including any visually truncated part).
    package private(set) var name: UserText

    /// An invitation naming the caller with their current portrait.
    package init(content: RingMirrorContent, name: UserText, face: AvatarContent, onPress: @escaping (CallControl) -> Void) {
        self.content = content
        self.name = name
        let decline = CallFlatButton(
            state: CallControlState(control: .decline, availability: .available, reading: .notAToggle), look: .ringDecline, onPress: onPress)
        let accept = CallFlatButton(
            state: CallControlState(control: .answer, availability: .available, reading: .notAToggle), look: .ringJoin, glyph: .headphones,
            onPress: onPress)
        accept.keyEquivalent = "\r"
        buttons = [.decline: decline, .answer: accept]
        super.init(
            portrait: avatar, responses: [(decline, { decline.fittingWidth }), (accept, { accept.fittingWidth })],
            identifier: CallRegion.ringMirror, bodyFont: CallType.mirrorSentence, callerFont: CallType.mirrorName,
            colours: {
                let appearance = DesignAppearance($0)
                return (FabricColor.resolved(.ringCard, in: appearance).color, FabricColor.resolved(.onPrimary, in: appearance).color)
            })
        show(content, name: name, face: face)
    }

    /// The adapter requires the call's response handlers.
    package required init?(coder: NSCoder) { nil }

    /// The response button when the current invitation offers it.
    package func button(for control: CallControl) -> CallFlatButton? {
        guard let button = buttons[control], !button.isHidden else { return nil }
        return button
    }

    /// The full caller name and invitation kind VoiceOver reads.
    package var text: String { accessibilityLabel() ?? "" }

    /// Updates the available responses and the person whose call is ringing.
    func show(_ content: RingMirrorContent, name: UserText, face: AvatarContent) {
        self.content = content
        self.name = name
        avatar.show(face)
        for (control, button) in buttons {
            let state = content.controls.first { $0.control == control }
            button.isHidden = state == nil
            if let state {
                button.apply(state)
            }
        }
        buttons[.answer]?.show(glyph: content.kind.acceptSymbol)
        showInvitation(caller: name.revealForDisplay(), account: content.account?.revealForDisplay(),
                       kind: content.kind.line, status: content.answerStatus, spoken: content.kind.announcement(name))
    }
}
