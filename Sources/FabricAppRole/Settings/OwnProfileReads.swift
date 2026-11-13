internal import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricUI
internal import os

/// The user's own profile as the server holds it (`GET /profile/{userId}`), read for the whole account and shared by
/// everything that shows it (R094, 3.19): the account's own name in the rail, the account menu and the profile menu,
/// and Settings › Accounts' profile. One follower of the account's own member events reads it when following starts
/// (unless a reader already has) and again whenever a commit changes the name or the photo they state (a rename or a
/// new photo set on another device, which the server copies into the user's member events), and each finished read is
/// told to every listener, so an occasion sends one request however many surfaces show the profile. A read asked while
/// one is under way joins it, except a rename's, which waits for it and then reads, so a read asked before the rename
/// never stands for one after it. A change whose name and photo the last read already states sends nothing: Fabric's
/// own change reads the profile back after its write (`ProfileSettings`), and the member event the server then syncs
/// for it states what the read-back already showed; a read-back still under way is waited for and then compared. A
/// profile field that makes no member event (`m.tz`) is read again when Settings opens on the account
/// (`ProfileSettings.refresh()`).
///
/// ```swift
/// let reads = OwnProfileReads(feed: feed, read: { await OwnProfileReads.profile(of: user, account: key, sender: sender) },
///     storedProfile: { ... })
/// let registration = reads.observe { state, occasion in show(state) }
/// reads.startFollowing()
/// ```
@MainActor
package final class OwnProfileReads {
    /// The profile as last read.
    package private(set) var latest = OwnProfileState.notLoaded
    /// How many reads were sent (tests and diagnostics).
    package private(set) var sent = 0
    /// What the follower did with the renames it heard (tests and diagnostics).
    package private(set) var renames = OwnProfileRenames()
    /// Reads the profile from the server.
    private let reader: @Sendable () async -> OwnProfileState
    /// The name and photo the user's own stored member events state now.
    private let storedProfile: @Sendable () async -> StoredMemberProfile?
    /// The account's feed, whose membership commits the follower hears.
    private let feed: ChangeFeed
    /// The follower, counted in the feed's census.
    private let tasks: ModelTasks
    /// The callers waiting for the read under way, besides its reader; nil while none is under way.
    private var joined: [TrackedResumer<OwnProfileState, Never>]?
    /// The listeners, by the number of their registration.
    private var listeners: [UInt64: (OwnProfileState, OwnProfileOccasion) -> Void] = [:]
    /// The number of the last registration.
    private var lastListener: UInt64 = 0
    /// Whether the follower runs.
    private var following = false

    /// Reads made by `read` that follow `feed`'s membership commits through `storedProfile`.
    package init(
        feed: ChangeFeed, read: @escaping @Sendable () async -> OwnProfileState, storedProfile: @escaping @Sendable () async -> StoredMemberProfile?
    ) {
        self.feed = feed
        reader = read
        self.storedProfile = storedProfile
        tasks = ModelTasks(census: feed.census)
    }

    /// `GET /profile/{userId}` of `user` in `account` through `sender`.
    package nonisolated static func profile(of user: UserId, account: AccountKey, sender: any RequestSender) async -> OwnProfileState {
        do throws(NetworkFailure) {
            let received = try await sender.read(
                GetUserProfile(userId: user), scope: .account(account),
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: TraceID.random())))
            let value = received.value
            return .loaded(OwnProfile(displayName: value.displayname, avatar: value.avatarUrl, timeZone: SharedTimeZone(profileValue: value.mTz)))
        } catch {
            Log.ui.notice("the own profile could not be read: \(String(describing: error), privacy: .public)")
            return .failed(ConnectionNotice(error))
        }
    }

    /// Calls `listener` with each finished read and its occasion until the registration is dropped.
    package func observe(_ listener: @escaping (OwnProfileState, OwnProfileOccasion) -> Void) -> OwnProfileRegistration {
        lastListener &+= 1
        let number = lastListener
        listeners[number] = listener
        return OwnProfileRegistration { [weak self] in
            self?.listeners[number] = nil
        }
    }

    /// Starts the follower, once: it subscribes, then notes the stored name and photo, then reads, so a change committed
    /// in between is in the read and a later one wakes it with a name or photo that differs.
    package func startFollowing() {
        guard !following else {
            return
        }
        following = true
        let subscription = feed.subscribe([.membership])
        let storedProfile = storedProfile
        tasks.spawn { [weak self] in
            var stored = await storedProfile()
            _ = await self?.current(.started)
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                let now = await storedProfile()
                guard now != stored else {
                    continue
                }
                stored = now
                await self?.renamed(to: now)
            }
        }
    }

    /// A commit changed the name or photo the user's own member events state to `stored` (none when the store could not
    /// say): the profile is read again, unless the last read, or the read under way once it ends, already states that
    /// name and photo. That read is then the server's profile after the change (Fabric's own read-back after its write),
    /// so a second read would only fetch the same profile again.
    private func renamed(to stored: StoredMemberProfile?) async {
        renames.heard += 1
        if joined != nil {
            _ = await TrackedContinuation.wait { (resumer: TrackedResumer<OwnProfileState, Never>) in
                joined?.append(resumer)
            }
        }
        if let stored, case .loaded(let profile) = latest, Self.name(of: profile) == stored.name, profile.avatar == stored.photo.uri {
            renames.alreadyRead += 1
            return
        }
        _ = await read(.renamed)
        renames.read += 1
    }

    /// The profile's display name as the stored member events state one: none for a name that is absent or empty.
    private static func name(of profile: OwnProfile) -> StoredMemberName {
        guard let name = profile.displayName, !name.isEmpty else {
            return .unnamed
        }
        return .named(UserText(name))
    }

    /// The profile as last read; before a read has loaded it, a read for `occasion` (joining one under way).
    package func current(_ occasion: OwnProfileOccasion = .asked) async -> OwnProfileState {
        if case .loaded = latest {
            return latest
        }
        return await read(occasion)
    }

    /// Reads the profile and tells every listener; a read asked while one is under way joins it, a rename's waits for it
    /// and then reads.
    package func read(_ occasion: OwnProfileOccasion) async -> OwnProfileState {
        if joined != nil {
            let answer = await TrackedContinuation.wait { (resumer: TrackedResumer<OwnProfileState, Never>) in
                joined?.append(resumer)
            }
            guard occasion == .renamed else {
                return answer
            }
            return await read(.renamed)
        }
        joined = []
        sent += 1
        let state = await reader()
        let waiting = joined ?? []
        joined = nil
        latest = state
        for listener in listeners.values {
            listener(state, occasion)
        }
        for resumer in waiting {
            resumer.resume(returning: state)
        }
        return state
    }
}

/// What the own profile's follower did with the changes of the name or photo of the user's own member events it heard.
nonisolated package struct OwnProfileRenames: Sendable, Equatable {
    /// The renames heard: commits that changed the name the own member events state.
    package var heard = 0
    /// The renames read for, counted once the read ended.
    package var read = 0
    /// The renames whose name the last read already stated, so nothing was sent.
    package var alreadyRead = 0

    /// Counts of these numbers.
    package init(heard: Int = 0, read: Int = 0, alreadyRead: Int = 0) {
        self.heard = heard
        self.read = read
        self.alreadyRead = alreadyRead
    }
}

/// Why the own profile was read.
nonisolated package enum OwnProfileOccasion: Sendable, Equatable {
    /// The follower started.
    case started
    /// A commit changed the name or photo the user's own member events state.
    case renamed
    /// A reader asked: Settings' first showing, or the read-back after its own change.
    case asked
}

/// A registration of `OwnProfileReads.observe(_:)`; dropping it stops the calls.
@MainActor
package final class OwnProfileRegistration {
    /// Removes the listener.
    private let removal: () -> Void

    /// A registration that `removal` ends.
    init(removal: @escaping () -> Void) {
        self.removal = removal
    }

    /// Ends the registration.
    isolated deinit {
        removal()
    }
}
