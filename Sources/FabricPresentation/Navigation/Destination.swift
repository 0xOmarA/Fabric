package import FabricAPI
package import FabricCore
package import FabricRichText
package import FabricRuntime

/// Where navigation goes: parsed from `matrix:` URIs and matrix.to links, from notification activations, the dock
/// menu and the menus (ES 1.8.2).
///
/// A destination names an account, so a link clicked in one account's room opens in that account. An activation
/// arrives as an `x-fabric-open:` URL or an `activation_request` row, which PN's codec and resolver turn into store
/// identifiers; the composition root builds the destination from what they resolved.
nonisolated package enum Destination: Sendable, Hashable {
    /// A room by ID or alias, with routing servers.
    case room(AccountKey, FabricAPI.RoomOrAlias, via: [ServerName])
    /// An event, in the main timeline or a thread: notifications, search and pins, which name events of rooms the
    /// account is in.
    case event(AccountKey, RoomId, EventId, ThreadSelection)
    /// The room of a notification whose message is no longer available.
    case unavailableNotifiedMessage(AccountKey, RoomId)
    /// A room or an event a link named (a matrix.to permalink, a `matrix:` URI, a pill), with the link's routing
    /// servers and intent: the window opens it through its one membership-aware path (a joined room at once, an invite as
    /// the invite, any other room only after the user agreed to join it through `via`).
    case link(AccountKey, RoomLink)
    /// The direct chat with a user a `matrix:` URI asked for with `action=chat`: the existing one, else New Message
    /// offered for the user, asking first (spec appendices, "Matrix URI scheme").
    case chat(AccountKey, UserId)
    /// A user's profile.
    case user(AccountKey, UserId)
    /// A call action from a notification.
    case call(AccountKey, RoomId, CallID, CallAction)
    /// A missed call's Call Back: the room, where a voice call is placed through the header call button's rules.
    case callBack(AccountKey, RoomId)
    /// An invitation's conversation opened from the notification's Accept action.
    case invitation(AccountKey, RoomId)
    /// A settings pane (for example the background-delivery fix from a health banner), with the account it concerns when
    /// the opener names one (a verification notice of that account): Notifications and Privacy & Security then show that
    /// account rather than whichever one Settings chose last (DESIGN.md 3.24, "Rows that belong to one account").
    case settings(SettingsPane, account: AccountKey? = nil)
}

/// A room or an event a link names, as the window opens it.
nonisolated package struct RoomLink: Sendable, Hashable {
    /// The room, by ID or by an alias the server resolves first.
    package let room: FabricAPI.RoomOrAlias
    /// The event the link points at, when it is a permalink.
    package let event: EventId?
    /// The servers to join or preview through (spec appendices, "Routing": passed to `/join/{roomIdOrAlias}`).
    package let via: [ServerName]
    /// What the link asks for.
    package let intent: LinkIntent

    /// A link from its parts.
    package init(room: FabricAPI.RoomOrAlias, event: EventId?, via: [ServerName], intent: LinkIntent) {
        self.room = room
        self.event = event
        self.via = via
        self.intent = intent
    }
}

/// What a room link asks the client to do (spec appendices: a `matrix:` URI's `action`; no action only identifies the
/// room).
nonisolated package enum LinkIntent: Sendable, Hashable {
    /// Show the room or the event; a room the account is not in is offered for joining.
    case open
    /// `action=join`: join the room, asking first when the account is not already in it.
    case join
}

/// What a call notification's action asks for.
nonisolated package enum CallAction: Sendable, Hashable {
    /// Open the call window.
    case open
    /// Answer the call.
    case answer
    /// Decline the call.
    case decline
}

/// What the Settings window shows (DESIGN.md 3.24's pane list, ES 1.8.11): one row per signed-in account, opened on
/// one of its three tabs, then the nine panes. An account row names its account, so a destination such as the account
/// menu's Settings… lands on that account and never on whichever account happens to be shown.
nonisolated package enum SettingsPane: Sendable, Hashable {
    /// A signed-in account's form on `tab` (revision 2's `.accounts`).
    case account(AccountKey, tab: AccountSettingsTab)
    /// Notifications: background delivery, how and about what the chosen account notifies, keywords, exceptions.
    case notifications
    /// Appearance: text size and the conversation list's density.
    case appearance
    /// Messages & Media (revision 2's `.media` and General's conversation rows).
    case messagesAndMedia
    /// Keyboard shortcut preferences.
    case shortcuts
    /// Accessibility: automatic playback of animated images.
    case accessibility
    /// Calls: the camera of the next call and the capture permissions.
    case calls
    /// Privacy & Security (revision 2's `.security`): invitations, blocked people and the encryption card.
    case privacyAndSecurity
    /// Agents, with the request a destination selects in the apps card (agent access 4.4), or none.
    case agents(request: RequestCode?)
    /// Storage: space per account and damaged interface data.
    case storage
    /// Sync: how far the history of every conversation of the chosen account is on this Mac.
    case sync
    /// Device-wide software update controls.
    case softwareUpdates
    /// Advanced: input options, the developer toggle and Export Logs.
    case advanced

    /// The row of the pane list this pane is drawn under: an account's row, or one of the nine panes.
    package var row: SettingsPaneRow {
        switch self {
        case .account(let account, _): .account(account)
        case .notifications: .pane(.notifications)
        case .appearance: .pane(.appearance)
        case .messagesAndMedia: .pane(.messagesAndMedia)
        case .shortcuts: .pane(.shortcuts)
        case .accessibility: .pane(.accessibility)
        case .calls: .pane(.calls)
        case .privacyAndSecurity: .pane(.privacyAndSecurity)
        case .agents: .pane(.agents)
        case .storage: .pane(.storage)
        case .sync: .pane(.sync)
        case .softwareUpdates: .pane(.softwareUpdates)
        case .advanced: .pane(.advanced)
        }
    }
}

/// A selectable row of the Settings pane list (3.24): an account's row or one of the nine panes. "Add Account…" is a
/// command row and is never selected, so it is no case here.
nonisolated package enum SettingsPaneRow: Sendable, Hashable {
    /// The row of a signed-in account.
    case account(AccountKey)
    /// One of the nine panes.
    case pane(SettingsPaneKind)
}

/// Settings destinations, in navigation order where they are listed.
nonisolated package enum SettingsPaneKind: Sendable, Hashable, CaseIterable {
    /// Notifications.
    case notifications
    /// Appearance.
    case appearance
    /// Messages & Media.
    case messagesAndMedia
    /// Keyboard shortcut preferences.
    case shortcuts
    /// Calls.
    case calls
    /// Privacy & Security.
    case privacyAndSecurity
    /// Agents.
    case agents
    /// Storage.
    case storage
    /// Sync.
    case sync
    /// Software Updates.
    case softwareUpdates
    /// Advanced.
    case advanced
    /// Accessibility.
    case accessibility

    /// The pane order, including Agents for tests and direct destinations.
    package static let allCases: [Self] = [
        .notifications, .appearance, .messagesAndMedia, .accessibility, .shortcuts, .calls, .privacyAndSecurity, .agents, .storage, .sync, .softwareUpdates, .advanced,
    ]

    /// Agents is reachable through approval and operation notices in user builds. Test suites also use the list to set up access.
    package static func navigation(in channel: Channel) -> [Self] {
        channel == .tests ? allCases : allCases.filter { $0 != .agents }
    }

    /// The pane this row opens, with no request selected on Agents.
    package var pane: SettingsPane {
        switch self {
        case .notifications: .notifications
        case .appearance: .appearance
        case .messagesAndMedia: .messagesAndMedia
        case .shortcuts: .shortcuts
        case .accessibility: .accessibility
        case .calls: .calls
        case .privacyAndSecurity: .privacyAndSecurity
        case .agents: .agents(request: nil)
        case .storage: .storage
        case .sync: .sync
        case .softwareUpdates: .softwareUpdates
        case .advanced: .advanced
        }
    }
}

/// The three tabs every account's form has (3.24.2 to 3.24.4), the same three for a guest.
nonisolated package enum AccountSettingsTab: Sendable, Hashable, CaseIterable {
    /// Profile, presence, time zone, email and phone, password and the account-ending group.
    case accountInformation
    /// The devices list, the sign-in code slot and old session data.
    case devices
    /// The server and the identity server.
    case serverSettings
}

/// What a clicked link leads to.
nonisolated package enum LinkResolution: Sendable, Hashable {
    /// A Fabric destination.
    case destination(Destination)
    /// An `http`, `https` or `mailto` link, opened by the system with failures shown.
    case external(LinkURL)
    /// Not a link Fabric opens: other schemes, `@room`, text with more than one link.
    case unsupported
}

/// Parses links into destinations (ES 1.8.2): matrix.to permalinks and `matrix:` URIs through FabricRichText's
/// scanner, the one parser of those forms (ES 1.7.4), so a pill and a clicked link always agree.
///
/// Every room and event link becomes `Destination.link` with its `via` and intent, whether it names the room by ID or by
/// alias, so the window opens all of them through one membership-aware path; a user link opens the profile, or the
/// direct chat when a `matrix:` URI asks for it with `action=chat`.
nonisolated package enum DestinationParser {
    /// What `text` leads to when clicked in `account`: the whole text must be one link.
    package static func resolve(_ text: String, in account: AccountKey) -> LinkResolution {
        let matches = LinkScanner.matches(in: text)
        guard matches.count == 1, let match = matches.first, match.range == text.startIndex..<text.endIndex else {
            return .unsupported
        }
        switch match.kind {
        case .link(let url):
            switch url.destination {
            case .web(.http, _), .web(.https, _), .mailto: return .external(url)
            case .web(.ftp, _), .magnet: return .unsupported
            }
        case .mention(let target, let action):
            return resolve(MatrixLink(target: target, action: action), in: account)
        }
    }

    /// The destination of a pill's target in `account`.
    package static func resolve(_ target: MentionTarget, in account: AccountKey) -> LinkResolution {
        resolve(MatrixLink(target: target, action: nil), in: account)
    }

    /// The destination of a parsed link in `account`, with the action a `matrix:` URI asked for: `chat` on a user, and
    /// `join` on a room link only (DESIGN 3.15: the spec gives `join` a meaning only for a room, so an event link opens
    /// the event whatever it asks).
    package static func resolve(_ link: MatrixLink, in account: AccountKey) -> LinkResolution {
        switch link.target {
        case .user(let user):
            return .destination(link.action == .chat ? .chat(account, user) : .user(account, user))
        case .room(let room, let via):
            let intent: LinkIntent = link.action == .join ? .join : .open
            return .destination(.link(account, RoomLink(room: Self.room(room), event: nil, via: via, intent: intent)))
        case .event(let room, let event, let via):
            return .destination(.link(account, RoomLink(room: Self.room(room), event: event, via: via, intent: .open)))
        case .roomNotification:
            return .unsupported
        }
    }

    /// FabricRichText's room reference as FabricAPI's.
    private static func room(_ room: FabricRichText.RoomOrAlias) -> FabricAPI.RoomOrAlias {
        switch room {
        case .id(let id): .room(id)
        case .alias(let alias): .alias(alias)
        }
    }
}
