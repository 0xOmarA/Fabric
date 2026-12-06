package import FabricCore
internal import FabricStrings

/// What the details sheet of a room, group or space shows (DESIGN.md 3.13.2): the fixed header's parts and the About
/// tab's cards. The Members tab's rows come apart (`DetailsMembersContent`), since they follow the member list live.
///
/// ```swift
/// let content = DetailsSheetContent(
///     title: "Design Review", kind: .room(isPublic: false), notEncrypted: false, star: .off,
///     notifications: .defaultLevel(.mentionsAndKeywords), members: DetailsMembersTab(count: 8, requests: 0), settings: nil, about: cards)
/// ```
nonisolated package struct DetailsSheetContent: Sendable, Hashable {
    /// The conversation's or space's name.
    package let title: String
    /// What leads the title and which tabs the sheet has.
    package let kind: DetailsSheetKind
    /// Whether the "Not encrypted" badge follows the title (3.7.2's rule).
    package let notEncrypted: Bool
    /// The favourite pill, absent where Add to Favourites is not offered.
    package let star: HeaderStar
    /// The notification pill's level, nil where it is absent (a guest, a held conversation, a space).
    package let notifications: DetailsNotificationLevel?
    /// What the pill's menu offers: the room's default level and what Hide Alerts does there.
    package let notificationMenu: DetailsNotificationMenu
    /// The Members tab, nil for a space.
    package let members: DetailsMembersTab?
    /// The Settings tab, nil where the user may change nothing there.
    package let settings: DetailsSettingsTab?
    /// The About tab's cards, top to bottom.
    package let about: [DetailsCard]
    /// The room's ID under the About tab's cards, as Slack's Channel ID, nil where there is none to show.
    package let footnote: String?

    /// A sheet showing these parts; without a `notificationMenu`, the menu the level implies, its Hide Alerts silencing
    /// everything.
    package init(
        title: String, kind: DetailsSheetKind, notEncrypted: Bool, star: HeaderStar, notifications: DetailsNotificationLevel?,
        notificationMenu: DetailsNotificationMenu? = nil, members: DetailsMembersTab?, settings: DetailsSettingsTab?, about: [DetailsCard],
        footnote: String? = nil
    ) {
        self.footnote = footnote
        self.title = title
        self.kind = kind
        self.notEncrypted = notEncrypted
        self.star = star
        self.notifications = notifications
        self.notificationMenu = notificationMenu ?? DetailsNotificationMenu(implying: notifications ?? .defaultLevel(.everyMessage))
        self.members = members
        self.settings = settings
        self.about = about
    }

    /// The tabs in order: About, Members (Group kind only) and Settings where offered.
    package var tabs: [DetailsTab] {
        [.about] + (members == nil ? [] : [.members]) + (settings == nil ? [] : [.settings])
    }

    /// Whether the pills row shows: the Group kind always has it, holding whichever pills are offered.
    package var showsPills: Bool {
        if case .space = kind {
            return false
        }
        return star != .absent || notifications != nil
    }
}

/// What leads the sheet's title (3.13.2): a room's glyph, or a group's or space's 28 pt avatar.
nonisolated package enum DetailsSheetKind: Sendable, Hashable {
    /// A room: `number` when anyone may join, `lock` otherwise.
    case room(isPublic: Bool)
    /// A group of more than two people: its avatar.
    case group(AvatarContent)
    /// A space: its avatar; the sheet has About and Settings only.
    case space(AvatarContent)
}

/// One tab of the details sheet.
nonisolated package enum DetailsTab: Sendable, Hashable, CaseIterable {
    /// About.
    case about
    /// Members, with its count.
    case members
    /// Settings.
    case settings

    /// The tab's name.
    var title: String {
        switch self {
        case .about: L10n.detailsTabAbout()
        case .members: L10n.detailsTabMembers()
        case .settings: L10n.detailsTabSettings()
        }
    }
}

/// The Members tab's count and requests (3.13.2): everyone the tab lists, and the requests to join that add the dot.
nonisolated package struct DetailsMembersTab: Sendable, Hashable {
    /// The joined members (N28L-6); invited people and requests to join are not members yet.
    package let count: Int
    /// Requests to join waiting.
    package let requests: Int

    /// A tab counting `count`, with `requests` waiting.
    package init(count: Int, requests: Int) {
        self.count = count
        self.requests = requests
    }
}

/// The Settings tab's mark.
nonisolated package enum DetailsSettingsTab: Sendable, Hashable {
    /// The tab alone.
    case plain
    /// `exclamationmark.circle` after the label: [S18] recommends an upgrade.
    case upgradeRecommended
}

/// The room's default notification level, worked out from the push rules (3.13.4).
nonisolated package enum DetailsDefaultLevel: Sendable, Hashable {
    /// Every message notifies.
    case everyMessage
    /// Mentions and keywords notify.
    case mentionsAndKeywords
}

/// The notification level in effect (3.13.4).
nonisolated package enum DetailsNotificationLevel: Sendable, Hashable {
    /// No room or override rule: the room's default.
    case defaultLevel(DetailsDefaultLevel)
    /// Notify for Every Message in a mentions-only room.
    case everyMessage
    /// Mentions and keywords in a room whose default is every message: the room rule that does not notify (C-423).
    case mentionsAndKeywords
    /// Hide Alerts.
    case hidden

    /// The level's short title, as the pill and the Person kind's pop-up show it.
    package var title: String {
        switch self {
        case .defaultLevel(.everyMessage), .everyMessage: L10n.detailsLevelEveryMessage()
        case .defaultLevel(.mentionsAndKeywords), .mentionsAndKeywords: L10n.detailsLevelMentions()
        case .hidden: L10n.detailsLevelHidden()
        }
    }

    /// `bell.and.waves.left.and.right` while every message notifies, `bell` for mentions and keywords, and `bell.slash`
    /// while alerts are hidden: the menu's symbols. The pill draws Slack's own ringing bell in place of the first
    /// (`ringsBell`, `SlackComposerGlyph.allNewPosts`).
    var symbol: SymbolName {
        switch self {
        case .defaultLevel(.everyMessage), .everyMessage: .bellAndWavesLeftAndRight
        case .defaultLevel(.mentionsAndKeywords), .mentionsAndKeywords: .bell
        case .hidden: .bellSlash
        }
    }

    /// Whether every message notifies: the pill and the header show Slack's "All new posts" bell, two short arcs at its
    /// shoulders.
    package var ringsBell: Bool {
        switch self {
        case .defaultLevel(.everyMessage), .everyMessage: true
        case .defaultLevel(.mentionsAndKeywords), .mentionsAndKeywords, .hidden: false
        }
    }
}

/// A card of the details (C67): an optional caption over rows.
nonisolated package struct DetailsCard: Sendable, Hashable {
    /// The 12 pt Semibold `metaText` caption over the card, if any.
    package let caption: String?
    /// The rows, top to bottom.
    package let rows: [DetailsRow]

    /// A card of `rows` under an optional `caption`.
    package init(caption: String? = nil, rows: [DetailsRow]) {
        self.caption = caption
        self.rows = rows
    }
}

/// One row of a details card, in one of 3.13.2's forms.
nonisolated package enum DetailsRow: Sendable, Hashable {
    /// A 13 pt Bold label over a 14 pt value, with an optional trailing link and leading avatar.
    case label(DetailsLabelRow)
    /// A 44 pt row with a small switch trailing.
    case toggle(title: String, isOn: Bool, toggle: DetailsToggle)
    /// A 44 pt row that pushes a page, with an optional symbol, trailing value and subtitle.
    case disclosure(DetailsDisclosureRow)
    /// A 44 pt row with a trailing pop-up: the notification level.
    case notificationLevel(title: String, level: DetailsNotificationLevel, menu: DetailsNotificationMenu)
    /// A 44 pt row with an optional trailing value, no control and no chevron.
    case staticValue(symbol: SymbolName?, title: String, value: String?)
    /// A 44 pt row whose title is the action, in `link` or `destructive`.
    case action(title: String, symbol: SymbolName?, isDestructive: Bool, command: DetailsCommand)
    /// A 44 pt row with a trailing pop-up of choices, the chosen one checked (the Encryption page's "Send message keys to:").
    case choice(DetailsChoiceRow)
    /// Sentences in 13 pt `metaText`, as many lines as they take.
    case note(String)
    /// A 32 pt conversation row: its 20 pt avatar and name; a click does its command.
    case conversation(DetailsConversationRow)
    /// A 32 pt row holding one link in `link` at the row's inset, underlined while hovered (C41): Show More at the end of
    /// a list the server pages (3.13.11).
    case link(title: String, command: DetailsCommand)
    /// A 54 pt row holding one small outlined button (C67) at the row's inset: Try Again after the server did not answer
    /// (3.13.11).
    case button(title: String, command: DetailsCommand)

    /// Whether the row is a subtitle row (3.13.2): a disclosure with a subtitle.
    var subtitle: String? {
        if case .disclosure(let row) = self {
            return row.subtitle
        }
        return nil
    }
}

/// A label row's parts.
nonisolated package struct DetailsLabelRow: Sendable, Hashable {
    /// The 13 pt Bold label.
    package let label: String
    /// The value in `bodyText`, or the placeholder in `metaText`.
    package let value: String
    /// Whether the value is a placeholder ("Add a topic").
    package let isPlaceholder: Bool
    /// The 48 pt avatar leading the row (the Name row).
    package let avatar: AvatarContent?
    /// The trailing link ("Edit", "Copy Link").
    package let link: DetailsLink?
    /// Whether the value's web addresses are links, in `link` and opened by a click (the Topic row, 3.13.2's "links
    /// active"); every other value is plain text, so an address or a name holding a domain reads as written.
    package let linksActive: Bool
    /// The glyph before the value: a room's `#` or padlock before its name, as Slack's "Channel name" sets it.
    package let valueGlyph: DetailsValueGlyph?
    /// The value's bold and italic runs: a topic's HTML rendering sets some of its words in bold, as Slack's topic does.
    package let emphasis: [DetailsEmphasis]

    /// A label row.
    package init(
        label: String, value: String, isPlaceholder: Bool = false, avatar: AvatarContent? = nil, link: DetailsLink? = nil, linksActive: Bool = false,
        valueGlyph: DetailsValueGlyph? = nil, emphasis: [DetailsEmphasis] = []
    ) {
        self.label = label
        self.value = value
        self.isPlaceholder = isPlaceholder
        self.avatar = avatar
        self.link = link
        self.linksActive = linksActive
        self.valueGlyph = valueGlyph
        self.emphasis = emphasis
    }
}

/// A run of a label row's value set in bold or italic, in the value's UTF-16 offsets.
nonisolated package struct DetailsEmphasis: Sendable, Hashable {
    /// Where the run starts.
    package let location: Int
    /// How long it is.
    package let length: Int
    /// Whether it is bold.
    package let bold: Bool
    /// Whether it is italic.
    package let italic: Bool

    /// A run of these parts.
    package init(location: Int, length: Int, bold: Bool, italic: Bool) {
        self.location = location
        self.length = length
        self.bold = bold
        self.italic = italic
    }
}

/// The glyph a label row's value starts with.
nonisolated package enum DetailsValueGlyph: Sendable, Hashable {
    /// A room anyone, or anyone in its spaces, may join: `#`.
    case number
    /// A room people must be invited to or ask to join: the filled padlock.
    case lock

    /// The glyph of a room under `rule`, as the sidebar, the header, the composer and the details title draw it
    /// (`StoredRoomAccess`): `#` for `public` and `restricted`, the padlock for every other rule.
    package init(joinRule rule: RoomJoinRule) {
        switch rule {
        case .publicRoom, .restricted: self = .number
        case .invite, .knock, .knockRestricted, .unrecognised: self = .lock
        }
    }
}

/// A trailing link of a label row.
nonisolated package struct DetailsLink: Sendable, Hashable {
    /// The words.
    package let title: String
    /// What it does.
    package let command: DetailsCommand

    /// A link titled `title` doing `command`.
    package init(title: String, command: DetailsCommand) {
        self.title = title
        self.command = command
    }
}

/// A disclosure row's parts.
nonisolated package struct DetailsDisclosureRow: Sendable, Hashable {
    /// The 15 pt leading symbol, if any.
    package let symbol: SymbolName?
    /// The title.
    package let title: String
    /// The trailing value in `metaText`, if any.
    package let value: String?
    /// The one-line subtitle under the title, if any.
    package let subtitle: String?
    /// The page it pushes.
    package let command: DetailsCommand

    /// A disclosure row.
    package init(symbol: SymbolName? = nil, title: String, value: String? = nil, subtitle: String? = nil, command: DetailsCommand) {
        self.symbol = symbol
        self.title = title
        self.value = value
        self.subtitle = subtitle
        self.command = command
    }
}

/// A row of choices: its title and a pop-up of items, the chosen one checked.
nonisolated package struct DetailsChoiceRow: Sendable, Hashable {
    /// The title.
    package let title: String
    /// The items, top to bottom.
    package let items: [DetailsChoiceItem]
    /// The index of the chosen item.
    package let chosen: Int
    /// The index of the item a separator follows, if any.
    package let separatorAfter: Int?

    /// A row titled `title` offering `items`, `chosen` checked, a separator after `separatorAfter`.
    package init(title: String, items: [DetailsChoiceItem], chosen: Int, separatorAfter: Int? = nil) {
        self.title = title
        self.items = items
        self.chosen = chosen
        self.separatorAfter = separatorAfter
    }
}

/// One item of a row of choices.
nonisolated package struct DetailsChoiceItem: Sendable, Hashable {
    /// The words.
    package let title: String
    /// What choosing it does.
    package let command: DetailsCommand

    /// An item titled `title` doing `command`.
    package init(title: String, command: DetailsCommand) {
        self.title = title
        self.command = command
    }
}

/// A conversation row: the conversation's avatar and name, and what a click does.
nonisolated package struct DetailsConversationRow: Sendable, Hashable {
    /// The normal picker row or a shared conversation at the compact C34 pitch.
    package enum Style: Sendable, Hashable {
        /// The Add Conversations picker.
        case standard
        /// A room with a usable name.
        case shared
        /// A room waiting for its summary.
        case pending
        /// The summary read finished without a usable room name.
        case unavailable
    }

    /// The conversation's name.
    package let name: String
    /// Its 20 pt avatar.
    package let avatar: AvatarContent
    /// What a click or VoiceOver's press does.
    package let command: DetailsCommand
    /// Whether the shared room has a usable title and target.
    package let style: Style

    /// A row of `name` with `avatar` doing `command`.
    package init(name: String, avatar: AvatarContent, command: DetailsCommand, style: Style = .standard) {
        self.name = name
        self.avatar = avatar
        self.command = command
        self.style = style
    }
}

/// Who receives the room keys of messages sent from this Mac (EI 1.18): the Encryption page's "Send message keys to:".
nonisolated package enum DetailsKeySharing: Sendable, Hashable, CaseIterable {
    /// Every device of every member, verified or not (`allDevices`): the most open choice, listed first.
    case everyone
    /// Devices their owners verified (`crossSignedOnly`), the account default.
    case verifiedDevices
    /// Also people who don't verify (`crossSignedOrIdentityless`).
    case unverifiedPeople
    /// Only people the user verified (`verifiedUsersOnly`).
    case verifiedPeople
}

/// The switches of the details.
nonisolated package enum DetailsToggle: Sendable, Hashable {
    /// Send Read Receipts.
    case readReceipts
    /// Show Joins and Leaves.
    case showJoinsAndLeaves

    /// The sentence beside the switch's checkbox, saying what it does.
    var line: String {
        switch self {
        case .readReceipts: L10n.detailsSendReadReceiptsLine()
        case .showJoinsAndLeaves: L10n.detailsShowJoinsAndLeavesLine()
        }
    }
}

/// What the notification level menu offers (3.13.4).
nonisolated package struct DetailsNotificationMenu: Sendable, Hashable {
    /// The room's default level, which names the default item.
    package let defaultLevel: DetailsDefaultLevel
    /// Whether Hide Alerts would keep mentions and keywords notifying (the room rule) or silence everything (the
    /// override).
    package let hideKeepsMentions: Bool

    /// A menu for a room whose default is `defaultLevel`.
    package init(defaultLevel: DetailsDefaultLevel, hideKeepsMentions: Bool) {
        self.defaultLevel = defaultLevel
        self.hideKeepsMentions = hideKeepsMentions
    }

    /// The menu a level implies when nothing else is known: Notify for Every Message is offered only over a mentions-only
    /// default, and Hide Alerts writes the override.
    package init(implying level: DetailsNotificationLevel) {
        switch level {
        case .defaultLevel(let base): defaultLevel = base
        case .everyMessage, .hidden: defaultLevel = .mentionsAndKeywords
        case .mentionsAndKeywords: defaultLevel = .everyMessage
        }
        hideKeepsMentions = false
    }

    /// The items in order: the default, Notify for Every Message where the default is mentions-only or Mentions and
    /// keywords where it is every message, Hide Alerts.
    package var levels: [DetailsNotificationLevel] {
        [.defaultLevel(defaultLevel), defaultLevel == .mentionsAndKeywords ? .everyMessage : .mentionsAndKeywords, .hidden]
    }
}

/// What a control of the details asks the window to do.
nonisolated package enum DetailsCommand: Sendable, Hashable {
    /// Close the sheet or panel.
    case close
    /// Go back from a pushed page.
    case back
    /// Change Name and Photo.
    case editName
    /// The Settings tab with the topic field focused.
    case editTopic
    /// Copy the conversation's link.
    case copyLink
    /// Copy the room's ID (the About tab's footnote).
    case copyRoomID
    /// The Encryption page.
    case encryption
    /// A switch moved to the value.
    case toggle(DetailsToggle, Bool)
    /// A notification level chosen.
    case notificationLevel(DetailsNotificationLevel)
    /// The favourite pill.
    case favourite
    /// Report Conversation….
    case reportConversation
    /// Leave this Conversation.
    case leave
    /// Forget Conversation….
    case forget
    /// Remove from List….
    case removeFromList
    /// Browse Conversations (a space).
    case browseConversations
    /// Invite People… (a space) or Add People (the Members tab).
    case invitePeople
    /// Add Conversations… (a space).
    case addConversations
    /// Leave Space….
    case leaveSpace
    /// Verify the person: the one-to-one conversation's other person, or the person page's.
    case verify
    /// The Shared Conversations page.
    case sharedConversations
    /// The Members tab listing only the people with devices they have not verified (the Encryption page's count).
    case showUnverifiedPeople
    /// The Server Administration page.
    case serverAdministration
    /// The person page's Message button: a one-to-one conversation with the page's person.
    case message
    /// The user's own page's Set a status: Account Information at its Status field.
    case setStatus
    /// The user's own page's Edit and Upload Photo: Account Information.
    case editOwnProfile
    /// The profile's call button.
    case call
    /// A member row: the person page.
    case member(UserId)
    /// Go to Earlier Conversation: the conversation this one replaced, which the account is in; sends nothing.
    case goToEarlierConversation
    /// Join Earlier Conversation: joins the conversation this one replaced, which the account is not in, and opens it.
    case joinEarlierConversation
    /// Approve on an Asked to Join row: invite the person.
    case approveRequest(UserId)
    /// Decline on an Asked to Join row: refuse the person's request.
    case declineRequest(UserId)
    /// A pending invitation by email's Revoke: the invitation of this token.
    case revokeInvite(String)
    /// "Send message keys to:" chose a policy for the conversation; nil is Use Default.
    case keySharing(DetailsKeySharing?)
    /// A conversation row of Shared Conversations: open the conversation.
    case openConversation(RoomId)
    /// The Activity row: open the conversation's Activity sheet (DESIGN 3.8.8.5).
    case activityLines
    /// A conversation row of Add Conversations…: place the conversation in the space.
    case addConversation(RoomId)
    /// Show More at the end of a list the server pages.
    case showMore
    /// Try Again after the server did not answer.
    case tryAgain
    /// A link of the topic was clicked: open it as a clicked link of a message opens.
    case openLink(String)
}

extension DetailsCommand {
    /// What a row doing the command says in its tooltip and its VoiceOver help, where its words alone do not say all it
    /// does: a join the people of the room see.
    package var help: String? {
        switch self {
        case .joinEarlierConversation: L10n.detailsJoinEarlierConversationHelp()
        default: nil
        }
    }
}
