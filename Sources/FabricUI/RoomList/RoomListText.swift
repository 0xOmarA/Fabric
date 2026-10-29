internal import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
package import FabricSync
package import Foundation

/// The words of a room row (ES 1.8.4, 1.8.9): its title, preview, badge, and the label VoiceOver reads ("name, unread
/// and mention counts, preview"), from FabricStrings and the badge formatter.
nonisolated package enum RoomListText {
    /// The title as shown: plain names as they are, Fabric's sentences ("Alice, Bob and 3 others") from the strings.
    package static func title(_ title: RoomTitle, locale: Locale) -> String {
        switch title {
        case .plain(let text):
            return text.revealForDisplay()
        case .sentence(.heroesAndOthers(let names, let others)):
            return L10n.roomTitleNamesAndOthers(names: joined(names, locale: locale), others: others)
        case .sentence(.emptyRoom(let former)) where former.isEmpty:
            return L10n.roomTitleEmpty()
        case .sentence(.emptyRoom(let former)):
            return L10n.roomTitleEmptyWas(names: joined(former, locale: locale))
        case .sentence(.invitation(let inviter)):
            return L10n.roomTitleInvitation(inviter: inviter)
        }
    }

    /// The second line.
    package static func preview(_ preview: RoomPreview) -> String {
        switch preview {
        case .text(let text): text.revealForDisplay()
        case .undecryptable: L10n.timelineUndecryptable()
        case .fromUnverifiedDevice(let sender): L10n.roomPreviewFromUnverifiedDevice(sender: sender)
        case .redacted: L10n.timelineRedacted()
        case .media: L10n.roomPreviewAttachment()
        case .outgoing: L10n.timelineSending()
        case .none: ""
        }
    }

    /// The badge's text: an exact count, "n+" for a lower bound, a dot for quiet unread; empty for none.
    package static func badge(_ badge: RoomBadge, locale: Locale) -> String {
        switch badge {
        case .highlight(let count), .notify(let count): CountFormatter.text(of: count, locale: locale)
        case .quiet, .markedUnread: "•"
        case .none, .notCounted: ""
        }
    }

    /// What VoiceOver reads for a row: name, counts, state, preview.
    package static func accessibilityLabel(of item: RoomListItem, locale: Locale) -> String {
        var parts = [title(item.title, locale: locale)]
        switch item.badge {
        case .highlight(let count): parts.append(L10n.a11yMentionCount(count: CountFormatter.text(of: count, locale: locale)))
        case .notify(let count): parts.append(L10n.a11yUnreadCount(count: CountFormatter.text(of: count, locale: locale)))
        case .quiet: parts.append(L10n.a11yUnreadQuiet())
        case .markedUnread: parts.append(L10n.a11yMarkedUnread())
        case .none, .notCounted: break
        }
        switch item.health {
        case .healthy: break
        case .degraded: parts.append(L10n.a11yRepairing())
        }
        let preview = preview(item.preview)
        if !preview.isEmpty {
            parts.append(preview)
        }
        return parts.joined(separator: ", ")
    }

    /// The list's status line for the account's freshness; nil while live.
    package static func status(_ freshness: StreamFreshness) -> String? {
        switch freshness {
        case .live: nil
        case .catchingUp: L10n.listCatchingUp()
        case .offline: L10n.timelineGapOffline()
        case .neverLoaded: L10n.roomListLoading()
        }
    }

    /// Names joined by the locale's list format.
    private static func joined(_ names: [UserText], locale: Locale) -> UserText {
        UserText(names.map { $0.revealForDisplay() }.formatted(.list(type: .and).locale(locale)))
    }
}
