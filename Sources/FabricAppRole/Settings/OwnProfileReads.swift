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
/// (unless a reader already has) and again whenever a commit changes the name they state (a rename on another
/// device), and each finished read is
/// told to every listener, so an occasion sends one request however many surfaces show the profile. A read asked while
/// one is under way joins it, except a rename's, which waits for it and then reads, so a read asked before the rename
/// never stands for one after it.
///
/// ```swift
/// let reads = OwnProfileReads(feed: feed, read: { await OwnProfileReads.profile(of: user, account: key, sender: sender) },
///     storedName: { ... })
/// let registration = reads.observe { state, occasion in show(state) }
/// reads.startFollowing()
/// ```
@MainActor
package final class OwnProfileReads {
    /// The profile as last read.
    package private(set) var latest = OwnProfileState.notLoaded
    /// How many reads were sent (tests and diagnostics).
    package private(set) var sent = 0
    /// Reads the profile from the server.
    private let reader: @Sendable () async -> OwnProfileState
    /// The name the user's own stored member events state now.
    private let storedName: @Sendable () async -> StoredMemberName?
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

    /// Reads made by `read` that follow `feed`'s membership commits through `storedName`.
    package init(
        feed: ChangeFeed, read: @escaping @Sendable () async -> OwnProfileState, storedName: @escaping @Sendable () async -> StoredMemberName?
    ) {
        self.feed = feed
        reader = read
        self.storedName = storedName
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

    /// Starts the follower, once: it subscribes, then notes the stored name, then reads, so a rename committed in
    /// between is in the read and a later one wakes it with a name that differs.
    package func startFollowing() {
        guard !following else {
            return
        }
        following = true
        let subscription = feed.subscribe([.membership])
        let storedName = storedName
        tasks.spawn { [weak self] in
            var stored = await storedName()
            _ = await self?.current(.started)
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                let now = await storedName()
                guard now != stored else {
                    continue
                }
                stored = now
                _ = await self?.read(.renamed)
            }
        }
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

/// Why the own profile was read.
nonisolated package enum OwnProfileOccasion: Sendable, Equatable {
    /// The follower started.
    case started
    /// A commit changed the name the user's own member events state.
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
