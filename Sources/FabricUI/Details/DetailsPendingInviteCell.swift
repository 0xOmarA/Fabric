internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricStrings

/// A pending invitation by email in the Members tab's Invited group (3.13.5; `third_party_invites.md`,
/// `m.room.third_party_invite`): the name the inviter's client gave the invitee, never the address itself, and whether
/// the user may revoke it (their power reaches the room's `invite` level, the level the event's auth rule asks).
nonisolated package struct DetailsPendingInvite: Sendable, Hashable, Identifiable {
    /// The invitation's token, its state key.
    package let id: String
    /// The invitee's name as the inviter's client gave it.
    package let name: String
    /// The display name or user ID of the person who invited.
    package let inviter: String?
    /// Whether Revoke shows.
    package let revocable: Bool

    /// An invitation of its parts.
    package init(token: String, name: String, revocable: Bool, inviter: String? = nil) {
        id = token
        self.name = name
        self.revocable = revocable
        self.inviter = inviter
    }
}

/// The pending invitation uses the Members portrait and secondary-line slots with an optional Revoke action.
final class DetailsPendingInviteCell: NSView {
    /// The shared member identity and invitation action slots.
    private let face: DetailsMemberRowFace
    /// The invitation's stable local identity and visible facts.
    let invite: DetailsPendingInvite
    /// Revoke, where the current member can reach it.
    let revoke: DetailsPillButton
    /// What Revoke does.
    private let revoked: @MainActor () -> Void

    /// Gives the shared row its monogram and the invitation's name and pending state.
    init(invite: DetailsPendingInvite, revoked: @escaping @MainActor () -> Void) {
        self.invite = invite
        self.revoked = revoked
        // A × alone, named for VoiceOver and on hover, so the address and who sent it read whole at the panel's 320 pt
        // (N28M-25: a 95 pt Revoke cut both).
        let revoke = DetailsPillButton(symbol: .xmark, title: nil)
        self.revoke = revoke
        let avatar = AvatarView(side: DetailsMetrics.memberAvatar, surface: .card)
        avatar.show(.roomMonogram(roomID: invite.id, name: invite.name))
        let name = detailsLabel(invite.name, font: DetailsType.memberName)
        let status = invite.inviter.map { L10n.detailsPendingInvitationBy(name: UserText($0)) } ?? L10n.detailsPendingInvitation()
        let detail = detailsLabel(status, font: DetailsType.memberCoverage)
        face = DetailsMemberRowFace(inset: DetailsMetrics.sideInset, portrait: avatar, name: name, detail: detail, actions: revoke) { edge, height in
            guard !revoke.isHidden else { return edge }
            let width = revoke.fittingWidth
            let size = revoke.size.height
            revoke.frame = CGRect(x: edge - width, y: (height - size) / 2, width: width, height: size)
            return revoke.frame.minX - DetailsMemberRowMetrics.gutter
        }
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.memberRow))
        addSubview(face)
        revoke.target = self
        revoke.action = #selector(revokeClicked(_:))
        revoke.isHidden = !invite.revocable
        showRevoking(false)
        // The cell's separate native target reads the invitation once and leaves Revoke reachable on its own.
        let target = RowPressTarget()
        target.install(in: self)
        target.role = .staticText
        target.read = { [invite.name, status].joined(separator: ", ") }
    }

    /// Rows are built around their current invitation.
    required init?(coder: NSCoder) { nil }

    /// Shows the held operation with the same native action and row.
    func showRevoking(_ revoking: Bool) {
        let host = revoking ? FormKit.window(of: revoke) : nil
        let hadFocus = host?.firstResponder === revoke
        revoke.isEnabled = !revoking && invite.revocable
        if hadFocus {
            host?.selectKeyView(following: revoke)
        }
        revoke.label = revoking ? L10n.detailsRevokingInvitation() : nil
        revoke.setVoiceOverLabel(revoking ? L10n.detailsRevokingInvitation() : L10n.detailsRevokeInviteOf(name: invite.name))
        revoke.toolTip = revoke.accessibilityLabel()
        needsLayout = true
    }

    /// Runs the existing revocation action.
    @objc private func revokeClicked(_ sender: Any?) { revoked() }

    /// Resolves the invitation's native text colours in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The invitation uses the same text roles as a member row.
    override func layout() {
        let appearance = DesignAppearance(effectiveAppearance)
        face.memberName.textColor = FabricColor.resolved(.nameText, in: appearance).color
        face.memberDetail.textColor = FabricColor.resolved(.metaText, in: appearance).color
        face.frame = bounds
        face.needsLayout = true
        super.layout()
    }
}
