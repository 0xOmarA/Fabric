package import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricSync
package import FabricWork
internal import os

/// Block and Unblock (`ignore_users.md`: "To ignore a user, effectively blocking them, the client should add the target
/// user to the `m.ignored_user_list` event in their account data"; DESIGN 3.13's "Block Alice…", C14's invite bar,
/// 3.24's Blocked People), and the list they change.
///
/// `ignore` and `unignore` each record one shared-document edit of `m.ignored_user_list` (DC 13.3: read the latest copy,
/// add `{user: {}}` or remove the user's key, `PUT`, read back) through the account's command submitter, as the
/// notification settings do, so another device's entries, their objects and unknown keys survive. The account's own
/// user is refused before anything is recorded: the specification does not let a user ignore themselves, and the
/// server would refuse it. A guest is refused through its capabilities (`AccountAction.ignoreUser`, ES 1.4.7): account
/// data is not among the requests `guest_access.md` lists.
///
/// The reads are the store's: what sync last delivered, so a recorded block shows once the server's document comes
/// back, and a model reads again on the account feed's `accountData` scope. Hiding an ignored user's messages, invites
/// and previews is DC's at read time (DC 9.9), not this backend's.
///
/// ```swift
/// let outcome = await surface.ignoredUsers.ignore(alice, capabilities: session.capabilities.current)
/// let blocked = try await surface.ignoredUsers.list()
/// ```
nonisolated package struct IgnoredUsersBackend: Sendable {
    /// The account's own user, who cannot be ignored.
    private let ownUser: UserId
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's command submitter.
    private let commands: any CommandSubmitter

    /// The backend of `ownUser`'s account over its `readers` and `commands`.
    package init(ownUser: UserId, readers: ReaderPool, commands: any CommandSubmitter) {
        self.ownUser = ownUser
        self.readers = readers
        self.commands = commands
    }

    /// Records that the account ignores `user`, as an account of `capabilities`.
    package func ignore(_ user: UserId, capabilities: AccountCapabilities) async -> IgnoreOutcome {
        await record(.add(user), for: user, capabilities: capabilities)
    }

    /// Records that the account no longer ignores `user`, as an account of `capabilities`.
    package func unignore(_ user: UserId, capabilities: AccountCapabilities) async -> IgnoreOutcome {
        await record(.remove(user), for: user, capabilities: capabilities)
    }

    /// The ignored users as the store holds them, sorted by user ID.
    package func list() async throws(StoreFailure) -> [UserId] {
        try await readers.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.list(in: snapshot) }.value
    }

    /// Whether the store's list holds `user`: a person's Block or Unblock state.
    package func isIgnored(_ user: UserId) async throws(StoreFailure) -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.contains(user, in: snapshot) }.value
    }

    /// Records `patch` unless the account's own user or a guest asks.
    private func record(_ patch: IgnorePatch, for user: UserId, capabilities: AccountCapabilities) async -> IgnoreOutcome {
        guard user != ownUser else {
            return .refusedOwnUser
        }
        guard capabilities.availability(of: .ignoreUser) == .offered else {
            return .needsFullAccount
        }
        do {
            let keyed = try KeyedDocumentEdit(.ignoredUsers(patch))
            _ = try await commands.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
            return .recorded
        } catch {
            Log.ui.error("an ignore-list edit could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }
}

/// What Block or Unblock did.
nonisolated package enum IgnoreOutcome: Sendable, Equatable {
    /// The edit was recorded; the owner sends it, and the list shows it once sync echoes the document.
    case recorded
    /// The account's own user was named; nothing was recorded or sent.
    case refusedOwnUser
    /// A guest asked; nothing was recorded, and the surface explains that this needs a full account (ES 1.4.7).
    case needsFullAccount
    /// The edit could not be recorded (the inbox could not be written); nothing was sent.
    case failed
}
