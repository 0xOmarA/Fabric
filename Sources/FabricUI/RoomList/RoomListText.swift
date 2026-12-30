package import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import Foundation

/// The access rule's glyph in the sidebar.
extension RoomAccessGlyph {
    /// The glyph shown beside this access rule in the sidebar and Mentions.
    package var sidebarSymbol: SymbolName { self == .open ? .number : .lock }
}

/// The words of a room row (ES 1.8.4, 1.8.9): its title, preview, badge, and the label VoiceOver reads ("name, unread
/// and mention counts, preview"), from FabricStrings and the badge formatter.
nonisolated package enum RoomListText {
    /// The row's help tag: the whole label of a row whose name is cut short, and for a conversation with one person,
    /// that person's full user ID on its own line.
    package static func helpTag(peer: UserId?, truncated: String?) -> String? {
        let lines = [truncated, peer?.rawValue].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The name of a conversation the account is not in, as a person reads it (the owner's report of 2026-11-24): the
    /// name the server gives, else its main address without "#" and server, else "Unnamed conversation"; never its ID.
    package static func unjoinedName(_ name: String?, address: String?) -> String {
        if let name, !name.isEmpty {
            return name
        }
        if let local = address?.drop(while: { $0 == "#" }).split(separator: ":", maxSplits: 1).first, !local.isEmpty {
            return String(local)
        }
        return L10n.roomTitleUnnamed()
    }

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
        case .sentence(.unnamed):
            return L10n.roomTitleUnnamed()
        }
    }

    /// The second line.
    package static func preview(_ preview: RoomPreview) -> String {
        switch preview {
        case .exchange(let earlier, let latest): (earlier + [latest]).map { $0.revealForDisplay() }.joined(separator: "\n")
        case .text(let text): text.revealForDisplay()
        case .undecryptable: L10n.timelineUndecryptable()
        case .fromUnverifiedDevice(let sender): L10n.roomPreviewFromUnverifiedDevice(sender: sender)
        case .notEncrypted(let detail): L10n.roomPreviewNotEncrypted(preview: words(detail))
        case .yours(let detail): L10n.roomPreviewYours(preview: words(detail))
        case .groupMessage(let sender, let detail): L10n.roomPreviewGroupMessage(sender: name(of: .named(sender)), preview: words(detail))
        case .file(let name): L10n.previewFile(fileName: name.value)
        case .redacted: L10n.timelineRedacted()
        case .media: L10n.roomPreviewAttachment()
        case .outgoing: L10n.timelineSending()
        case .waitingSuspended: L10n.timelineWaitingSuspended()
        case .waitingBehindNotSent: L10n.roomPreviewWaitingBehindNotSent()
        case .invitation(let inviter): InviterText.invitedYou(inviter)
        case .requestSent: L10n.listRowRequestSent()
        case .event(let line): Self.line(line)
        case .none: ""
        }
    }

    private static func words(_ detail: ClearPreview) -> UserText {
        switch detail {
        case .text(let text): text
        case .file(let name): UserText(L10n.previewFile(fileName: name.value))
        case .media: UserText(L10n.roomPreviewAttachment())
        }
    }

    /// What a latest membership change or call says, as its transcript row does: "You joined", "Ben Ortiz was
    /// invited", "Ava Chen started a video call".
    package static func line(_ line: LatestEventLine) -> String {
        switch line {
        case .joined(let person): L10n.memberJoinedRoom(member: name(of: person))
        case .left(let person): L10n.memberLeftRoom(member: name(of: person))
        case .invited(let person): L10n.memberInvited(member: name(of: person))
        case .callStarted(let person, video: false): L10n.timelineCallStarted(sender: name(of: person))
        case .callStarted(let person, video: true): L10n.timelineVideoCallStarted(sender: name(of: person))
        case .verification(let request): VerificationLineText.sentence(of: request)
        }
    }

    /// The longest name a latest event line gives a person, in characters, the ellipsis included: a longer one is cut,
    /// so the line's own words ("started a video call", "joined") always fit in the row's two lines (look A87, 11-28).
    package static let eventNameLimit = 24

    /// The name a latest event line gives `person`: "You" for the account's own user; a name longer than
    /// `eventNameLimit` characters cut there with "…".
    private static func name(of person: PreviewPerson) -> UserText {
        switch person {
        case .you: UserText(L10n.timelineYou())
        case .named(let name):
            name.revealForDisplay().count <= eventNameLimit ? name : UserText(String(name.revealForDisplay().prefix(eventNameLimit - 1)) + "…")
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

    /// What VoiceOver reads for a mention count: "1 mention" and "3 mentions" for an exact count, "3+ mentions" for a
    /// lower bound.
    package static func mentionCount(_ count: BadgeCount) -> String {
        switch count {
        case .exact(let value): L10n.a11yMentionCount(count: value)
        case .atLeast(let value): L10n.a11yMentionCountAtLeast(count: value)
        }
    }

    /// What VoiceOver reads for a row: name, the person's presence where the row draws its mark ("Online", "Away", the
    /// words the member list reads), counts, state, preview.
    package static func accessibilityLabel(of item: RoomListItem, presence: PresenceMark? = nil, locale: Locale) -> String {
        var parts = [title(item.title, locale: locale)]
        if let address = item.addressLabel { parts.append(address.full) }
        switch presence {
        case .online: parts.append(L10n.detailsOnline())
        case .away: parts.append(L10n.detailsAway())
        case nil: break
        }
        switch item.badge {
        case .highlight(let count): parts.append(mentionCount(count))
        case .notify(let count): parts.append(L10n.a11yUnreadCount(count: CountFormatter.text(of: count, locale: locale)))
        case .quiet: parts.append(L10n.a11yUnreadQuiet())
        case .markedUnread: parts.append(L10n.a11yMarkedUnread())
        case .none, .notCounted: break
        }
        if item.alerts == .hidden {
            parts.append(L10n.a11yAlertsHidden())
        }
        if item.sendQueue == .failed {
            parts.append(L10n.a11yRoomNotDelivered())
        }
        if item.addressLabel == nil, let suffix = suffix(of: item) {
            parts.append(suffix)
        }
        switch item.health {
        case .healthy: break
        case .degraded: parts.append(L10n.a11yRepairing())
        }
        let preview = item.preview == .requestSent ? "" : preview(item.preview)
        if !preview.isEmpty {
            parts.append(preview)
        }
        return parts.joined(separator: ", ")
    }

    /// The grey suffix after a held row's name ("removed", "banned"), a knocked row's ("Request sent"), or the server of
    /// a person from another server named like someone the account knows (`RoomListItem.peerAside`); nil for every other
    /// row.
    package static func suffix(of item: RoomListItem) -> String? {
        switch item.standing {
        case .member: item.ownConversation ? L10n.listRowYou() : item.addressLabel?.text ?? item.peerAside?.rawValue
        case .knocked: L10n.listRowRequestSent()
        case .held(.removed): L10n.listRowRemoved()
        case .held(.banned): L10n.listRowBanned()
        }
    }

    /// The grey text after a compact invitation row's name: the inviter's user ID, which the standard row's preview
    /// line gives beside their name and a compact row, without that line, gives here (hostile-input A6); nil for any
    /// other row.
    package static func inviterSuffix(of item: RoomListItem) -> String? {
        guard case .invitation(let inviter) = item.preview else {
            return nil
        }
        return inviter.user.rawValue
    }

    /// A row's time: a DMs row's as Slack's DMs page writes it (`directMessageTime`), another's the time today, "Yesterday",
    /// the weekday within six days, then the month and day ("Apr 24", "Apr 24, 2025"); empty for a room never bumped.
    package static func time(of item: RoomListItem, style: RelativeTimeStyle, now: Date) -> String {
        let timestamp: Int64
        if let direct = item.directMessageDate {
            guard let known = direct.timestamp else { return "—" }
            timestamp = known
        } else {
            guard item.activity > 0 else { return "" }
            timestamp = item.activity
        }
        let date = TimeFormatter.date(of: WireNumber.pinnedInstant(timestamp))
        if item.directMessageDate != nil {
            return style.directMessageTime(of: date, now: now)
        }
        let formatter = style.formatter
        let format = Date.FormatStyle(locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone)
        switch style.day(of: date, now: now) {
        case .today, .yesterday, .thisWeek: return style.listTime(of: date, now: now)
        case .thisYear: return date.formatted(format.month(.abbreviated).day())
        case .earlier: return date.formatted(format.month(.abbreviated).day().year())
        }
    }

    /// The account's stream standing (ES 1.8.3) as the list pane's footer line [C36] (DESIGN.md 3.20.2), one way
    /// wherever it is drawn: the server out of reach while the network path is up (`serverUnreachable`) as "Can't reach
    /// example.org · Fabric will keep trying" with the outline triangle (`HealthLine.serverUnreachable`), never the
    /// offline line; no path (`noPath`) as nothing, since the network path's own offline line says it after its 3 s; the
    /// first sync's skeleton as a waiting line with the spinner; nil while live and while catching up, which is the
    /// catch-up's own progress line once it lasts (`HealthLine.catchingUp`), never a second line for the same fact.
    package static func freshnessLine(_ standing: StreamStanding, wording: HealthWording) -> HealthLine? {
        switch standing {
        case .serverUnreachable: HealthLine.serverUnreachable(wording)
        case .noPath: nil
        case .answering(.neverLoaded), .serverTrouble(.neverLoaded): HealthLine(glyph: .waiting, text: L10n.roomListLoading())
        case .answering(.live), .answering(.catchingUp), .serverTrouble(.live), .serverTrouble(.catchingUp): nil
        }
    }

    /// Names joined by the locale's list format.
    private static func joined(_ names: [UserText], locale: Locale) -> UserText {
        UserText(names.map { $0.revealForDisplay() }.formatted(.list(type: .and).locale(locale)))
    }
}
