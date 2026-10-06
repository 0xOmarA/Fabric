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
    /// An event, in the main timeline or a thread.
    case event(AccountKey, RoomId, EventId, ThreadSelection)
    /// A user's profile.
    case user(AccountKey, UserId)
    /// A call action from a notification.
    case call(AccountKey, RoomId, CallID, CallAction)
    /// A settings pane (for example the background-delivery fix from a health banner).
    case settings(SettingsPane)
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
    /// An event of a room named by alias: the alias is resolved (a server query) before the event can be opened.
    case aliasedEvent(AccountKey, RoomAlias, EventId, via: [ServerName])
    /// An `http`, `https` or `mailto` link, opened by the system with failures shown.
    case external(LinkURL)
    /// Not a link Fabric opens: other schemes, `@room`, text with more than one link.
    case unsupported
}

/// Parses links into destinations (ES 1.8.2): matrix.to permalinks and `matrix:` URIs through FabricRichText's
/// scanner, the one parser of those forms (ES 1.7.4), so a pill and a clicked link always agree.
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
        case .mention(let target):
            return resolve(target, in: account)
        }
    }

    /// The destination of a pill's target in `account`.
    package static func resolve(_ target: MentionTarget, in account: AccountKey) -> LinkResolution {
        switch target {
        case .user(let user):
            .destination(.user(account, user))
        case .room(.id(let room), let via):
            .destination(.room(account, .room(room), via: via))
        case .room(.alias(let alias), let via):
            .destination(.room(account, .alias(alias), via: via))
        case .event(.id(let room), let event, _):
            .destination(.event(account, room, event, .main))
        case .event(.alias(let alias), let event, let via):
            .aliasedEvent(account, alias, event, via: via)
        case .roomNotification:
            .unsupported
        }
    }
}
