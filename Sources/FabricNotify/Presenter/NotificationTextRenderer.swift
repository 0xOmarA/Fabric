package import FabricCore
package import FabricStringsBase
internal import FabricSync
internal import FabricVoIP

/// Renders a notification's typed text into the title, subtitle and body the presenter shows (PN 1.7.10, 1.8.6),
/// with `FabricStrings` tables in the one bundle.
///
/// User content is only ever an argument of a template (C98): names, previews and file names are inserted by
/// `FabricStrings`' single-pass formatter, isolated in FSI/PDI, and never scanned again. Every key has a base
/// template compiled into the binary and the resolver drops unusable translations, so a broken translation can
/// never suppress a notification or leave it blank (C104). The privacy level was applied when the ledger built the
/// text, so nothing hidden is here to render. The warning of a message from another user's session names the session
/// owner by user ID, which a display name cannot imitate; W14.14's presenter may show DC's label instead where
/// DESIGN 3.27's rules allow (CR-W7-22).
///
/// | Text | Title | Subtitle | Body |
/// |------|-------|----------|------|
/// | message, placeholder | room, or the sender in a two-member room | sender in groups and account when several are signed in | preview, "New message" |
/// | message from another user's session | as a message | as a message | "Unconfirmed sender, via" the owner's user ID, then the preview on its own line (alone at `senderOnly`) |
/// | message from an unverified device | as a message | as a message | "Alice sent a message from an unverified device", no preview |
/// | message in clear in an encrypted room | as a message | as a message | "Not encrypted", then the preview on its own line (alone at `senderOnly`) |
/// | invite, calls, summary, alerts naming a room | room | none | the case's string |
/// | activity, verification request, health | "Fabric" | none | the case's string |
///
/// ```swift
/// let renderer = NotificationTextRenderer(resolver: .main)
/// let content = renderer.render(request.text)
/// ```
package struct NotificationTextRenderer: Sendable {
    /// The translations in use.
    package let resolver: L10nResolver

    /// A renderer over `resolver`.
    package init(resolver: L10nResolver) {
        self.resolver = resolver
    }

    /// The rendered text of a ledger notification.
    package func render(_ text: NotificationText) -> RenderedNotificationText {
        render(text, accountForSubtitle: nil)
    }

    /// The rendered text in a multi-account setting. Generic hidden previews carry no identity.
    package func render(_ text: NotificationText, accountForSubtitle account: UserId?) -> RenderedNotificationText {
        switch text {
        case .message(let room, let sender, let preview):
            return conversation(room: room, sender: sender, account: account, body: body(of: preview, sender: sender))
        case .messageViaOtherUsersDevice(let room, let sender, let owner, let preview):
            let warning = L10n.notificationUnconfirmedSenderVia(owner: UserText(owner.user.rawValue), resolver: resolver)
            let shown: String =
                switch preview {
                case .hidden: warning
                case .text, .emote, .media, .file, .poll: warning + "\n" + body(of: preview, sender: sender)
                }
            return conversation(room: room, sender: sender, account: account, body: shown)
        case .messageNotEncrypted(let room, let sender, let preview):
            let warning = L10n.notificationNotEncrypted(resolver: resolver)
            let shown: String =
                switch preview {
                case .hidden: warning
                case .text, .emote, .media, .file, .poll: warning + "\n" + body(of: preview, sender: sender)
                }
            return conversation(room: room, sender: sender, account: account, body: shown)
        case .messageFromUnverifiedDevice(let room, let sender):
            return conversation(
                room: room, sender: sender, account: account,
                body: L10n.notificationFromUnverifiedDevice(sender: sender.userText, resolver: resolver))
        case .newMessage(let room, let sender):
            return conversation(room: room, sender: sender, account: account, body: L10n.notificationNewMessage(resolver: resolver))
        case .invite(let room, let inviter):
            return roomTitled(room, body: L10n.inviteBody(inviter: inviter.userText, resolver: resolver))
        case .incomingCall(let room, let caller, .voice):
            return roomTitled(room, body: L10n.incomingVoiceCall(caller: caller.userText, resolver: resolver))
        case .incomingCall(let room, let caller, .video):
            return roomTitled(room, body: L10n.incomingVideoCall(caller: caller.userText, resolver: resolver))
        case .callWaiting(let room, let caller, _):
            return roomTitled(room, body: L10n.callWaiting(caller: caller.userText, resolver: resolver))
        case .missedCall(let room, let caller, .voice):
            return roomTitled(room, body: L10n.missedVoiceCall(caller: caller.userText, resolver: resolver))
        case .missedCall(let room, let caller, .video):
            return roomTitled(room, body: L10n.missedVideoCall(caller: caller.userText, resolver: resolver))
        case .unsupportedCall(let room, let caller):
            return roomTitled(room, body: L10n.unsupportedCall(caller: caller.userText, resolver: resolver))
        case .summary(let room, let count):
            return roomTitled(room, body: summary(room, count: count))
        case .activity:
            return fabricTitled(body: L10n.notificationNewActivity(resolver: resolver))
        case .verificationRequest(_, .ownDevice, true):
            return fabricTitled(body: L10n.verificationRequestOwnDevice(resolver: resolver))
        case .verificationRequest(_, .user(let requester), true):
            return fabricTitled(body: L10n.verificationRequestUser(requester: requester.userText, resolver: resolver))
        case .verificationRequest(_, .ownDevice, false):
            return fabricTitled(body: L10n.verificationRequestOwnDeviceUnsupported(resolver: resolver))
        case .verificationRequest(_, .user(let requester), false):
            return fabricTitled(body: L10n.verificationRequestUserUnsupported(requester: requester.userText, resolver: resolver))
        case .responseNotSent(let room, .guestsNotAllowed):
            return roomTitled(room, body: L10n.responseNotSentGuestsNotAllowed(resolver: resolver))
        case .responseNotSent(let room, .blockedByPolicy), .responseNotSent(let room, .interactiveAuthRequired), .responseNotSent(let room, .signedOut),
            .responseNotSent(let room, .failed):
            return roomTitled(room, body: L10n.responseNotSent(resolver: resolver))
        case .quarantinedActivity(let room):
            return roomTitled(room, body: L10n.quarantinedActivity(resolver: resolver))
        }
    }

    /// The rendered text of a health notice.
    package func render(_ text: HealthText) -> RenderedNotificationText {
        switch text {
        case .accountPaused(let account):
            return fabricTitled(body: L10n.healthNoticeAccountPaused(account: account.user.rawValue, resolver: resolver))
        case .agentPaused:
            return fabricTitled(body: L10n.healthNoticeAgentPaused(resolver: resolver))
        case .agentUpdated:
            return fabricTitled(body: L10n.healthNoticeAgentUpdated(resolver: resolver))
        }
    }

    /// A message or placeholder: the sender is the title in a two-member room, alongside the account in groups.
    private func conversation(room: RoomLabel, sender: SenderLabel, account: UserId?, body: String) -> RenderedNotificationText {
        switch RoomLabelText.shape(of: room) {
        case .twoMember:
            let subtitle = account.map { Self.isolated(UserText($0.rawValue)) }
            return RenderedNotificationText(title: Self.isolated(sender.userText), subtitle: subtitle, body: body)
        case .group:
            let subtitle = if let account {
                L10n.notificationGroupSenderAndAccount(sender: sender.userText, account: account.rawValue, resolver: resolver)
            } else {
                Self.isolated(sender.userText)
            }
            return RenderedNotificationText(title: RoomLabelText.title(room), subtitle: subtitle, body: body)
        }
    }

    /// A text titled with its room.
    private func roomTitled(_ room: RoomLabel, body: String) -> RenderedNotificationText {
        RenderedNotificationText(title: RoomLabelText.title(room), subtitle: nil, body: body)
    }

    /// A text titled "Fabric", for texts that name no room.
    private func fabricTitled(body: String) -> RenderedNotificationText {
        RenderedNotificationText(title: L10n.notificationHiddenTitle(resolver: resolver), subtitle: nil, body: body)
    }

    /// The known message count, the mention subtotal when present, and the separate unfilled-gap notice (PN 1.7.5).
    private func summary(_ room: RoomLabel, count: SummaryCount) -> String {
        let title = RoomLabelText.userText(room)
        let headline = count.mentions > 0
            ? L10n.roomSummaryWithMentions(room: title, count: count.messages, mentions: count.mentions, resolver: resolver)
            : L10n.roomSummary(room: title, count: count.messages, resolver: resolver)
        return count.more == .unfilledGap ? headline + "\n" + L10n.roomSummaryMoreMessages(resolver: resolver) : headline
    }

    /// The body of a message preview.
    private func body(of preview: MessagePreview, sender: SenderLabel) -> String {
        switch preview {
        case .text(let text): Self.isolated(text)
        case .emote(let action): L10n.previewEmote(sender: sender.userText, action: action, resolver: resolver)
        case .media(.image): L10n.previewImage(resolver: resolver)
        case .media(.video): L10n.previewVideo(resolver: resolver)
        case .media(.audio): L10n.previewAudio(resolver: resolver)
        case .media(.sticker): L10n.previewSticker(resolver: resolver)
        case .media(.location): L10n.previewLocation(resolver: resolver)
        case .file(let file): resolver.render(.previewFile, arguments: [.user(file.name)])
        case .poll(let question): L10n.previewPoll(question: question, resolver: resolver)
        case .hidden: L10n.notificationNewMessage(resolver: resolver)
        }
    }

    /// User text on its own, isolated like any argument, without leaving its wrapper outside `FabricStrings`.
    static func isolated(_ text: UserText) -> String {
        L10nFormatter.format(RoomLabelText.alone, arguments: [.user(text)])
    }
}

/// The text the presenter shows.
package struct RenderedNotificationText: Sendable, Equatable {
    /// `title`.
    package let title: String
    /// `subtitle`, absent when the notification has none.
    package let subtitle: String?
    /// `body`.
    package let body: String

    /// A text from its parts.
    package init(title: String, subtitle: String?, body: String) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }
}

/// How room labels become titles, and the user text agent access's send notice names a room by.
package enum RoomLabelText {
    /// A template that is one text argument: the argument isolated, nothing else.
    static let alone = L10nTemplate(segments: [.placeholder(L10nPlaceholder(position: .p1, kind: .text))])

    /// Whether the room reads as a conversation with one other person (heroes of one, nobody else) or a group.
    enum Shape {
        /// A two-member room.
        case twoMember
        /// Any other room.
        case group
    }

    /// The shape of a room by its label.
    static func shape(of room: RoomLabel) -> Shape {
        switch room.name {
        case .heroes(let names, let others) where names.count == 1 && others == 0: .twoMember
        case .heroes, .named, .alias, .empty, .invitedBy, .roomId: .group
        }
    }

    /// The title of a room: its name, alias, heroes, former members or inviter, isolated.
    static func title(_ room: RoomLabel) -> String {
        switch room.name {
        case .alias(let alias): L10nFormatter.format(alone, arguments: [.plain(alias.rawValue)])
        case .roomId(let id): L10nFormatter.format(alone, arguments: [.plain(id.rawValue)])
        case .named, .heroes, .empty, .invitedBy: NotificationTextRenderer.isolated(userText(room))
        }
    }

    /// The room's label as user text: the name, the heroes or former members joined by ", " with the count of
    /// further members, the inviter, or the alias or room ID.
    package static func userText(_ room: RoomLabel) -> UserText {
        switch room.name {
        case .named(let name): name
        case .alias(let alias): UserText(alias.rawValue)
        case .roomId(let id): UserText(id.rawValue)
        case .invitedBy(let inviter): inviter
        case .heroes(let names, let others): joined(names, others: others)
        case .empty(let former): joined(former, others: 0)
        }
    }

    /// Names joined by ", ", with "+N" for further members, built from the wrapped names only.
    private static func joined(_ names: [UserText], others: Int) -> UserText {
        let parts = names.map { L10nFormatter.format(alone, arguments: [.user($0)]) }
        let more = others > 0 ? ["+\(others)"] : []
        return UserText((parts + more).joined(separator: ", "))
    }
}

/// Labels as the user text the strings take.
extension SenderLabel {
    /// The display name, or the full user ID while the name is not known (PN 1.7.10).
    fileprivate var userText: UserText {
        switch self {
        case .name(let name): name
        case .userId(let id): UserText(id.rawValue)
        }
    }
}
