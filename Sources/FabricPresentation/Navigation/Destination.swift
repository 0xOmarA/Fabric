package import FabricAPI
package import FabricCore
package import FabricRichText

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
    /// A settings pane (for example the background-delivery fix from a health banner).
    case settings(SettingsPane)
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

/// The panes of Settings (ES 1.8.11).
nonisolated package enum SettingsPane: Sendable, Hashable, CaseIterable {
    /// Accounts and sessions.
    case accounts
    /// Notifications, with the background-delivery preference and the agent's status.
    case notifications
    /// Recovery, backup, cross-signing, verification, key export and import.
    case security
    /// Appearance and text size.
    case appearance
    /// Media and previews, cache use and Clear Media Cache.
    case media
    /// Calls: devices and permissions.
    case calls
    /// Storage: damaged files and their recovery.
    case storage
    /// Export Logs and developer options.
    case advanced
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
