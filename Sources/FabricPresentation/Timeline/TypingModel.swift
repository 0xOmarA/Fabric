package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation
internal import os

/// Who is typing in one room (spec `typing_notifications.md`; DESIGN C12's typing bubble, the room list's typing line):
/// the users of the account's latest `m.typing` list for the room other than the account's own, in the server's order,
/// with their names in the room from the member-name lookup.
///
/// It reads the account's typing map (`EphemeralReading`, in the app the account's `AccountEphemeral`) and wakes on its
/// changes and on membership commits. Both wake one reading loop, so reads never overlap and each one is applied before
/// the next takes its snapshot: a slow read can never land after a newer one and put back a list that has ended. The list is the server's whole list each time (the map replaces it, never merges),
/// it empties when the account's sync stops (the relay goes empty when the lease ends) and while the account is not
/// joined to the room (a left room's last list is never shown). It is a value of its own beside the timeline's rows, so
/// typing traffic never lays rows out again.
///
/// ```swift
/// let typing = TypingModel(source: surface.ephemeral, room: room, account: me, readers: surface.readers, feed: surface.feed)
/// label.stringValue = typing.typing.map(\.name).description
/// ```
package final class TypingModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The model's listeners.
    private let tasks: ModelTasks
    /// The room.
    package let room: RoomId
    /// The account's own user, never listed.
    private let account: UserId
    /// The list shown now.
    private var stored: [TypingMember] = []
    /// How many reads the model has applied.
    private var storedApplications: UInt64 = 0
    /// Tests waiting for a number of applications.
    private var waiters: [ApplicationWaiter] = []

    /// The typing list of `room` read from `source`, named through `readers`, woken by `source` and `feed`'s membership
    /// commits; `account`'s own user never shows.
    package init(source: any EphemeralReading, room: RoomId, account: UserId, readers: ReaderPool, feed: ChangeFeed) {
        tasks = ModelTasks(census: feed.census)
        self.room = room
        self.account = account
        let changes = source.changes()
        let memberships = feed.subscribe([.membership])
        let reading = TypingRead(source: source, room: room, account: account, readers: readers)
        let wakes = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        tasks.spawn {
            for await _ in changes {
                wakes.continuation.yield(())
            }
        }
        tasks.spawn {
            for await _ in memberships.wakeups {
                _ = memberships.drain()
                wakes.continuation.yield(())
            }
        }
        tasks.spawn { [weak self] in
            self?.apply(await reading.current())
            for await _ in wakes.stream {
                self?.apply(await reading.current())
            }
        }
    }

    /// The users typing in the room other than the account's own, in the server's order.
    package var typing: [TypingMember] {
        registrar.access(self, keyPath: \.typing)
        return stored
    }

    /// How many reads the model has applied (tests and diagnostics).
    package var applications: UInt64 {
        registrar.access(self, keyPath: \.applications)
        return storedApplications
    }

    /// Returns once the model has applied at least `count` reads, or the calling task is cancelled.
    package func applied(atLeast count: UInt64) async {
        guard storedApplications < count, !Task.isCancelled else {
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            waiters.append(ApplicationWaiter(count: count, resumer: resumer))
        }
    }

    /// Shows `list` and wakes the waiters it satisfies.
    private func apply(_ list: [TypingMember]) {
        if list != stored {
            registrar.withMutation(of: self, keyPath: \.typing) {
                stored = list
            }
        }
        registrar.withMutation(of: self, keyPath: \.applications) {
            storedApplications &+= 1
        }
        let reached = waiters.filter { $0.count <= storedApplications }
        waiters.removeAll { $0.count <= storedApplications }
        for waiter in reached {
            waiter.resumer.resume(returning: ())
        }
    }
}

/// One user typing, with their name in the room.
nonisolated package struct TypingMember: Sendable, Equatable {
    /// The user.
    package let user: UserId
    /// Their disambiguated name in the room, when the summary projection named them.
    package let name: MemberNameLookup

    /// A member from its parts.
    package init(user: UserId, name: MemberNameLookup) {
        self.user = user
        self.name = name
    }
}

/// A test waiting for the model's applications.
private struct ApplicationWaiter {
    /// The count it waits for.
    let count: UInt64
    /// Ends its tracked wait (backbone 3.7), so a test parked here is idle to a manual clock.
    let resumer: TrackedResumer<Void, Never>
}

/// Reads one room's typing list with names, off the main actor.
nonisolated private struct TypingRead: Sendable {
    /// The account's typing map.
    let source: any EphemeralReading
    /// The room.
    let room: RoomId
    /// The account's own user.
    let account: UserId
    /// The store's readers.
    let readers: ReaderPool

    /// The current list: empty while the account is not joined to the room or the store cannot be read.
    func current() async -> [TypingMember] {
        let users = (source.snapshot().typing[room] ?? []).filter { $0 != account }
        let room = room
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [TypingMember] in
                guard case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot),
                    meta.ownMembership == .joined
                else {
                    return []
                }
                return try users.map { user throws(StoreFailure) in
                    TypingMember(user: user, name: try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot))
                }
            }.value
        } catch {
            Log.ui.error("the typing list could not be named: \(String(describing: error), privacy: .public)")
            return []
        }
    }
}
