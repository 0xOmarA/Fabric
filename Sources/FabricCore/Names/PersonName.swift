internal import Foundation

/// The one rule for how Fabric names a person (lead, owner's report of 2026-11-23): every list row, header, tab, card,
/// pill, search result and notification shows a person's display name alone. The store keeps the room's disambiguated
/// form, `name (user id)`, which the Matrix specification uses when two members of one room share a name; only that
/// conversation's sender lines and member list show the ID, beside the name. Every other reader of a stored name takes
/// `alone(_:)` of it.
///
/// ```swift
/// PersonName.alone("Alice (@alice:example.org)")    // "Alice"
/// PersonName.alone("x > y (not an id)")             // unchanged
/// ```
package enum PersonName {
    /// `name` without a disambiguating ` (user id)` at its end, when what is in the brackets is a Matrix user ID and a
    /// name is left before it; `name` itself otherwise.
    package static func alone(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.range(of: " (@", options: .backwards) else {
            return name
        }
        let id = name[name.index(open.lowerBound, offsetBy: 2)..<name.index(before: name.endIndex)]
        let before = name[..<open.lowerBound]
        guard (try? UserId(String(id))) != nil, before.contains(where: { !$0.isWhitespace }) else {
            return name
        }
        return String(before)
    }
}

/// What a surface shows dimmed beside a person's name, never inside it (lead, 2026-11-23).
///
/// - `userId`: inside one conversation's transcript and member list, when another member who is in it now has exactly
///   the name this person shows.
/// - `server`: a person on another server than the account's whose name looks like the name of someone the account
///   shares a conversation with, who is not on that person's server ("example.org").
///
/// Two people on the account's own server with alike names are two people with the same name, as in Slack: nothing is
/// shown beside either.
package enum PersonAside: Sendable, Hashable {
    /// The person's user ID.
    case userId(UserId)
    /// The person's server.
    case server(ServerName)

    /// The text shown.
    package var text: String {
        switch self {
        case .userId(let user): user.rawValue
        case .server(let server): server.rawValue
        }
    }
}
