package import FabricCore
internal import FabricStrings

/// User text as a menu item draws it (DESIGN.md 3.19, 3.3.4): the account menu's and the profile menu's titles name an
/// account by the display name its user chose, which an `NSMenuItem` takes as plain text. The view layer reveals it
/// here, once, for drawing (BB 7.3).
package enum MenuText {
    /// The text of `name`, for a menu item's title.
    package static func name(_ name: UserText) -> String {
        name.revealForDisplay()
    }
}

/// One name across the workspace shortcuts, switcher and Preferences. A second
/// local sign-in can share even the full Matrix ID of the first.
nonisolated package struct AccountCaption {
    package let name: String
    package let user: String
    package let handle: String?
    package let session: String?

    package var address: String { session.map { "\(user) · \($0)" } ?? user }

    /// Single-line choices reserve the shorter handle for matching names.
    package var choice: String {
        let title = handle.map { name == user ? name : "\(name) (\($0))" } ?? name
        return session.map { "\(title) · \($0)" } ?? title
    }

    package static func list(_ entries: [(user: UserId, name: String)]) -> [Self] {
        let users = entries.map(\.user)
        let shared = DisplayNames.ambiguousIDs(entries)
        return entries.enumerated().map { index, item in
            let session = sessionLabel(at: index, among: users)
            let id = item.user.rawValue
            var handle: String?
            if shared.contains(item.user) || session != nil {
                let local = String(id.prefix { $0 != ":" })
                let repeated = users.contains { $0 != item.user && $0.rawValue.hasPrefix(local + ":") }
                handle = repeated ? id : local
            }
            return Self(name: item.name, user: id, handle: handle, session: session)
        }
    }

    /// The registry order is shared by every picker, including before the other profiles have loaded.
    package static func sessionLabel(at index: Int, among users: [UserId]) -> String? {
        let user = users[index]
        guard users.firstIndex(of: user) != users.lastIndex(of: user) else { return nil }
        return L10n.accountSession(number: users[..<index].count { $0 == user } + 1)
    }
}
