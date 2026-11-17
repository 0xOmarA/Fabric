internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import os

/// Keeps an open person page or profile panel current with what the person changes about themselves on any device,
/// while it is open:
///
/// - a new name or photo: the server writes both into the person's member events, which sync brings; a commit that
///   changes the name or photo the stored member events state for them (in the page's conversation when it has one)
///   reads their profile again, once, and `changed` shows it;
/// - a time zone (`m.tz`): in no member event, so no sync carries it; the profile is read again when the app becomes
///   active, at most once per `OwnProfileActivationSpacing.interval` after the last read, never on a timer.
///
/// `changed` gets the stored member profile (the room's name and photo for them) and the server's profile (their global
/// name, photo and time zone) together. Dropping the watch ends it; its listener is counted in the account feed's census.
///
/// ```swift
/// details.personWatch = PersonProfileWatch(of: bob, in: room, session: session) { stored, profile in show(stored, profile) }
/// ```
@MainActor
package final class PersonProfileWatch {
    /// The listener and the reads.
    private let tasks: ModelTasks
    /// The person.
    private let user: UserId
    /// The conversation whose member event names them first, if any.
    private let room: RoomId?
    /// The session whose store and server it reads.
    private weak var session: AccountSession?
    /// Shows a read.
    private let changed: @MainActor (StoredMemberProfile, ServerProfile) -> Void
    /// The name and photo the stored member events stated at the last read.
    private var known: StoredMemberProfile?
    /// When the last read ended.
    private var lastEnded: ContinuousClock.Instant?
    /// Whether a read is under way.
    private var reading = false
    /// The number of the newest read, the only one that shows (the once-and-order audit's T-3): an activation's read and
    /// a member change's read overlap, and the older one, ending last, would show the time zone it read before the newer.
    private var readNumber = 0
    /// Runs when a read has the server's profile and before it shows, with its number: a test's way to hold one read
    /// while a newer one shows. Nil in the app.
    package var profileRead: (@MainActor (Int) async -> Void)?
    /// How many reads were sent, by occasion (tests and diagnostics).
    package private(set) var reads = PersonProfileReads()

    /// Follows `user` (as `room` names them, when given) in `session`, from the page's own read that just ended, which
    /// the activation spacing counts from; `changed` runs after each read.
    init(
        of user: UserId, in room: RoomId?, session: AccountSession,
        changed: @escaping @MainActor (StoredMemberProfile, ServerProfile) -> Void
    ) {
        tasks = ModelTasks(census: session.surface.feed.census)
        self.user = user
        self.room = room
        self.session = session
        self.changed = changed
        lastEnded = session.surface.time.continuousNow
        let subscription = session.surface.feed.subscribe([.membership])
        tasks.spawn { [weak self] in
            self?.known = await self?.stored()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                guard let self else {
                    return
                }
                let now = await self.stored()
                guard let now, now != self.known else {
                    continue
                }
                self.known = now
                self.reads.memberChanges += 1
                await self.read()
            }
        }
    }

    /// The app became active: their profile is read again unless the last read ended less than the spacing before or one
    /// is under way, for a time zone they changed elsewhere.
    func activated() {
        guard let session, OwnProfileActivationSpacing.reads(now: session.surface.time.continuousNow, lastEnded: lastEnded, readUnderWay: reading)
        else {
            reads.activationsTooSoon += 1
            return
        }
        guard !reading else {
            return
        }
        reads.activations += 1
        tasks.spawn { [weak self] in
            await self?.read()
        }
    }

    /// The name and photo the stored member events state for the person now; none when the store could not say.
    private func stored() async -> StoredMemberProfile? {
        guard let readers = session?.surface.readers else {
            return nil
        }
        let (user, room) = (user, room)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                try StoredMemberNames.profile(of: user, preferring: room, in: snapshot)
            }.value
        } catch {
            Log.ui.error("a person's member events could not be read: \(cases: error)")
            return nil
        }
    }

    /// Reads the person's profile and shows it with what their member events state now.
    private func read() async {
        guard let session else {
            return
        }
        readNumber &+= 1
        let number = readNumber
        reading = true
        let profile = await session.personProfile(of: user)
        await profileRead?(number)
        let stored = await stored() ?? known ?? StoredMemberProfile(name: .unnamed, photo: .noPhoto)
        guard number == readNumber else {
            return
        }
        reading = false
        lastEnded = session.surface.time.continuousNow
        changed(stored, profile)
    }
}

/// What a person page's watch read for (tests and diagnostics).
package struct PersonProfileReads: Equatable {
    /// Reads for a change of the person's stored name or photo.
    package var memberChanges = 0
    /// Reads for an activation.
    package var activations = 0
    /// Activations too soon after a read, which read nothing.
    package var activationsTooSoon = 0
}
