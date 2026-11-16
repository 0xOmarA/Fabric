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
/// new photo on another device: the server writes both into the user's member events, which sync brings), and each
/// finished read is told to every listener, so an occasion sends one request however many surfaces show the profile.
/// A read asked while one is under way joins it, except a member change's, which waits for it and then reads, so a
/// read asked before the change never stands for one after it. A change whose name and photo the last read already
/// states sends nothing: Fabric's own edit reads the profile back after its write (`ProfileSettings`), and the member
/// event the server then syncs names what the read-back already showed; a read-back still under way is waited for and
/// then compared.
///
/// A profile field no member event carries (`m.tz`) reaches this Mac by no sync: the server says it only when asked.
/// The profile is therefore also read when Settings opens (`reread(.settingsOpened)`), where the person looks at it, and
/// when the app becomes active (`reread(.activated)`: the person is back at this Mac, after using another device
/// perhaps), never on a timer. An activation reads only when the last read ended `activationSpacing` (5 minutes) or more
/// before, on the injected clock, so switching between apps all day sends at most one read per 5 minutes per account,
/// and none while the person stays in Fabric; a read already under way is joined, never doubled.
///
/// ```swift
/// let reads = OwnProfileReads(feed: feed, read: { await OwnProfileReads.profile(of: user, account: key, sender: sender) },
///     stored: { ... }, activations: .spaced(by: { time.continuousNow }))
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
    /// The name and photo the user's own stored member events state now; none when the store could not say.
    private let stored: @Sendable () async -> StoredMemberProfile?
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
    /// Whether, and on which clock, activations read the profile.
    private let activationRule: OwnProfileActivationRule
    /// When the last read ended; nil before any.
    private var lastEnded: ContinuousClock.Instant?
    /// How many activations read the profile, and how many were too soon after a read (tests and diagnostics).
    package private(set) var activations = OwnProfileActivations()
    /// Called each time a caller of `read` starts waiting for the read under way (tests and diagnostics).
    package var joinedReadUnderWay: () -> Void = {}
    /// The least time from the end of one read to an activation's read (`OwnProfileActivationSpacing.interval`).
    package static let activationSpacing = OwnProfileActivationSpacing.interval

    /// Reads made by `read` that follow `feed`'s membership commits through `stored`, and the app's activations by
    /// `activations`.
    package init(
        feed: ChangeFeed, read: @escaping @Sendable () async -> OwnProfileState, stored: @escaping @Sendable () async -> StoredMemberProfile?,
        activations rule: OwnProfileActivationRule
    ) {
        self.feed = feed
        reader = read
        self.stored = stored
        activationRule = rule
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
            Log.ui.notice("the own profile could not be read: \(cases: error)")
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
        let stored = stored
        tasks.spawn { [weak self] in
            var known = await stored()
            _ = await self?.current(.started)
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                let now = await stored()
                guard now != known else {
                    continue
                }
                known = now
                await self?.renamed(to: now)
            }
        }
    }

    /// Reads the profile again for `moment`, since a field no member event carries (`m.tz`) may have changed on another
    /// device and nothing else says so: always when Settings opens, and on an activation only when the last read ended
    /// `activationSpacing` or more before. Nothing before the follower started (a quit during the launch sends
    /// nothing); a read under way is joined.
    package func reread(_ moment: OwnProfileRereading) async {
        guard following else {
            return
        }
        if case .activated = moment {
            guard case .spaced(let now) = activationRule else {
                return
            }
            guard OwnProfileActivationSpacing.reads(now: now(), lastEnded: lastEnded, readUnderWay: joined != nil) else {
                activations.tooSoon += 1
                return
            }
            activations.read += 1
        }
        _ = await read(.asked)
    }

    /// A commit changed the name or photo the user's own member events state to `profile` (none when the store could
    /// not say): the profile is read again, unless the last read, or the read under way once it ends, already states
    /// that name and photo. That read is then the server's profile after the change (Fabric's own read-back after its
    /// write), so a second read would only fetch the same again.
    private func renamed(to profile: StoredMemberProfile?) async {
        renames.heard += 1
        if joined != nil {
            _ = await TrackedContinuation.wait { (resumer: TrackedResumer<OwnProfileState, Never>) in
                joined?.append(resumer)
            }
        }
        if let profile, case .loaded(let read) = latest, Self.name(of: read) == profile.name, read.avatar == profile.photo.uri {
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

    /// Reads the profile and tells every listener; a read asked while one is under way joins it, a rename's and a
    /// read-back's wait for it and then read, since the read under way may have left before the change they follow.
    package func read(_ occasion: OwnProfileOccasion) async -> OwnProfileState {
        if joined != nil {
            let answer = await TrackedContinuation.wait { (resumer: TrackedResumer<OwnProfileState, Never>) in
                joined?.append(resumer)
                joinedReadUnderWay()
            }
            switch occasion {
            case .started, .asked:
                return answer
            case .renamed, .readBack:
                return await read(occasion)
            }
        }
        joined = []
        sent += 1
        let state = await reader()
        let waiting = joined ?? []
        joined = nil
        if case .spaced(let now) = activationRule {
            lastEnded = now()
        }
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

/// When the own profile is read again for what no member event carries.
nonisolated package enum OwnProfileRereading: Sendable, Equatable {
    /// The app became active: read unless a read ended less than `OwnProfileReads.activationSpacing` before.
    case activated
    /// Settings opened: read.
    case settingsOpened
}

/// Whether the own profile's reads follow the app's activations.
nonisolated package enum OwnProfileActivationRule: Sendable {
    /// An activation reads unless the last read ended less than `OwnProfileReads.activationSpacing` before, by this
    /// clock (the process's injected continuous clock).
    case spaced(by: @Sendable () -> ContinuousClock.Instant)
    /// Activations read nothing: reads of a backend that is not the account's shared one.
    case notFollowed
}

/// Whether an activation of the app reads the own profile: when no read ended yet, while one is under way (it joins
/// that read, sending nothing more), or when the last read ended `interval` or more before; so however often the person
/// switches to Fabric, an account sends at most one activation's read per `interval`.
nonisolated package enum OwnProfileActivationSpacing {
    /// The least time from the end of one read to an activation's read: 5 minutes.
    package static let interval: Duration = .seconds(300)

    /// Whether an activation at `now` reads, the last read having ended at `lastEnded` (none yet: nil).
    package static func reads(now: ContinuousClock.Instant, lastEnded: ContinuousClock.Instant?, readUnderWay: Bool) -> Bool {
        guard !readUnderWay, let lastEnded else {
            return true
        }
        return now - lastEnded >= interval
    }
}

/// What the own profile's reads did with the app's activations.
nonisolated package struct OwnProfileActivations: Sendable, Equatable {
    /// Activations that read the profile (or joined a read under way).
    package var read = 0
    /// Activations that came too soon after a read and sent nothing.
    package var tooSoon = 0

    /// Counts of these numbers.
    package init(read: Int = 0, tooSoon: Int = 0) {
        self.read = read
        self.tooSoon = tooSoon
    }
}

/// Why the own profile was read.
nonisolated package enum OwnProfileOccasion: Sendable, Equatable {
    /// The follower started.
    case started
    /// A commit changed the name or photo the user's own member events state.
    case renamed
    /// A reader asked: Settings' first showing or its opening, or the app's activation.
    case asked
    /// The read-back after the account's own change to its profile: it never joins a read that may have left before the
    /// write (opening Settings and turning Share my time zone on at once), whose answer would show the profile as it was,
    /// with nothing to correct it, since no member event carries the time zone.
    case readBack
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
