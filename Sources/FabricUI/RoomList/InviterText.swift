package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// The words that name who sent a pending invitation, for its row and its bar (hostile-input A6): the display name the
/// invitation gives, which the inviter chose and which can copy anyone's, always followed by their user ID.
///
/// ```swift
/// InviterText.invitedYou(InviterName(user: mallory, name: UserText("Alice Smith")))
/// // "Alice Smith (@mallory:evil.org) invited you"
/// ```
nonisolated package enum InviterText {
    /// The most characters of an inviter's display name a line keeps before their ID, so a long name never pushes the
    /// ID out of a one-line row.
    package static let nameLimit = 32

    /// "Sam Taylor (@sam:example.org) invited you"; "@sam:example.org invited you" when the invitation gives no name.
    package static func invitedYou(_ inviter: InviterName) -> String {
        guard let name = inviter.name else {
            return L10n.roomPreviewInvitation(inviter: UserText(inviter.user.rawValue))
        }
        return L10n.roomPreviewInvitationWithId(inviter: shortName(name), id: UserText(inviter.user.rawValue))
    }

    /// The inviter's name as `invitedYou` shows it, nil when the invitation gives none: the part a bar sets in Semibold.
    package static func shownName(of inviter: InviterName) -> String? {
        inviter.name.map { shortName($0).revealForDisplay() }
    }

    /// `name` cut to `nameLimit` characters with an ellipsis.
    package static func shortName(_ name: UserText) -> UserText {
        let text = name.revealForDisplay()
        guard text.count > nameLimit else {
            return name
        }
        return UserText(String(text.prefix(nameLimit - 1)) + "…")
    }
}
