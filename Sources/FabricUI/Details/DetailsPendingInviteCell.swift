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
    /// Whether Revoke shows.
    package let revocable: Bool

    /// An invitation of its parts.
    package init(token: String, name: String, revocable: Bool) {
        id = token
        self.name = name
        self.revocable = revocable
    }
}

/// The row of a pending invitation by email (3.13.5): the `envelope` glyph in the avatar's place, the invitee's name,
/// "Invited by email" in `metaText`, and Revoke for a user who may revoke it.
final class DetailsPendingInviteCell: NSView {
    /// The invitation.
    let invite: DetailsPendingInvite
    /// The glyph.
    private let glyph: NSImageView
    /// The name.
    private let name: NSTextField
    /// "Invited by email".
    private let kind = detailsLabel(L10n.detailsInvitedByEmail(), font: DetailsType.meta)
    /// Revoke.
    let revoke = DetailsPillButton(symbol: .xmark, title: L10n.detailsRevokeInvite())
    /// What Revoke does.
    private let revoked: @MainActor () -> Void

    /// A row of `invite` whose Revoke calls `revoked`.
    init(invite: DetailsPendingInvite, revoked: @escaping @MainActor () -> Void) {
        self.invite = invite
        self.revoked = revoked
        glyph = NSImageView(image: FabricSymbol.image(SymbolUse(.envelope, 18)) ?? NSImage())
        name = detailsLabel(invite.name, font: DetailsType.memberName)
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.memberRow))
        revoke.target = self
        revoke.action = #selector(revokeClicked(_:))
        revoke.isHidden = !invite.revocable
        revoke.setVoiceOverLabel(L10n.detailsRevokeInviteOf(name: invite.name))
        revoke.toolTip = revoke.accessibilityLabel()
        for view in [glyph, name, kind, revoke] as [NSView] {
            addSubview(view)
        }
        // VoiceOver reads the invitation through a target inside the cell (`RowPressTarget`): AppKit serves this view as
        // the row's cell, and a name on the cell itself is read again over what it holds. Revoke is a button of its own.
        let spoken = [invite.name, L10n.detailsInvitedByEmail()].joined(separator: ", ")
        let target = RowPressTarget()
        target.install(in: self)
        target.role = .staticText
        target.read = { spoken }
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Revoke was clicked.
    @objc private func revokeClicked(_ sender: Any?) {
        revoked()
    }

    /// The glyph in the avatar's square, the two lines beside it, Revoke at the trailing inset.
    override func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let side = DetailsMetrics.memberAvatar
        let x = DetailsMetrics.sideInset
        glyph.frame = CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
        glyph.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        revoke.sizeToFit()
        let revokeWidth = revoke.isHidden ? 0 : revoke.frame.width
        revoke.frame = CGRect(
            x: bounds.width - DetailsMetrics.sideInset - revokeWidth, y: (bounds.height - revoke.frame.height) / 2, width: revokeWidth,
            height: revoke.frame.height)
        let textX = x + side + 12
        let textWidth = max(0, revoke.frame.minX - 12 - textX)
        name.textColor = FabricColor.resolved(.nameText, in: appearance).color
        kind.textColor = FabricColor.resolved(.metaText, in: appearance).color
        name.sizeToFit()
        kind.sizeToFit()
        let total = name.frame.height + 2 + kind.frame.height
        let top = (bounds.height - total) / 2
        name.frame = CGRect(x: textX, y: top, width: textWidth, height: name.frame.height)
        kind.frame = CGRect(x: textX, y: name.frame.maxY + 2, width: textWidth, height: kind.frame.height)
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
