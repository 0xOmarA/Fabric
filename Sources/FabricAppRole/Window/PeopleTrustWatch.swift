internal import FabricCore
internal import FabricPresentation
internal import FabricStore
internal import FabricRuntime
internal import os

/// The trust of the people the window shows next to the shown conversation (DESIGN.md 3.14.5): its joined and invited
/// members, and any other person whose profile is open. Each person's trust is EI's, read at read time
/// (`PeopleTrust.person`); the watch keeps the last read only to tell the window what changed.
///
/// It reads everyone once, then again at a commit that changed the room's members or the account's own trust (the
/// user-signing key, the own identity), and in between only the people whose trust a commit touched (their keys,
/// devices, pins and verifications all mark `trust` at their user), so a large room is not read again for every
/// decrypted message.
@MainActor
final class PeopleTrustWatch {
    /// What the watch reads at: the changes to the room's members and every trust mark.
    nonisolated static let kinds: Set<InputKind> = [.membership, .trust]

    /// The conversation followed, if any.
    let room: RoomId?
    /// Its account.
    let account: AccountKey
    /// The trust last read, by person.
    private(set) var people: [UserId: PersonTrust] = [:]
    /// The people outside the room the window also shows (an open profile's), kept through a full read.
    private var extra: Set<UserId> = []
    /// How many reads ran (tests and diagnostics).
    private(set) var reads = 0
    /// The reads.
    private let tasks: ModelTasks
    /// The account's store.
    private let readers: ReaderPool
    /// The account's user, whose own trust is not a person's.
    private let user: UserId
    /// Runs after a read that changed someone's trust.
    private let changed: @MainActor () -> Void

    /// Follows the people of `room` (none without one) in `session`'s account; `changed` runs after every read that
    /// changed someone's trust.
    init(session: AccountSession, room: RoomId?, changed: @escaping @MainActor () -> Void) {
        self.room = room
        self.changed = changed
        account = session.surface.key
        readers = session.surface.readers
        user = session.surface.account.userId
        tasks = ModelTasks(census: session.surface.feed.census)
        let commits = session.surface.feed.subscribe(Self.kinds)
        let readers = readers
        let user = user
        tasks.spawn { [weak self] in
            var everyone = true
            var wakeups = commits.wakeups.makeAsyncIterator()
            repeat {
                var touched = Set<UserId>()
                for record in commits.drain() {
                    everyone = everyone || Self.readsEveryone(record.changes, room: room)
                    touched.formUnion(Self.touchedPeople(record.changes))
                }
                guard let known = self.map({ Set($0.people.keys) }), let extra = self?.extra else {
                    return
                }
                let stale = touched.intersection(known)
                guard everyone || !stale.isEmpty else {
                    continue
                }
                let full = everyone
                everyone = false
                self?.reads += 1
                let read = await Self.read(room: room, besides: user, people: full ? nil : stale, extra: extra, readers: readers)
                guard !Task.isCancelled, let self else {
                    return
                }
                if let read {
                    self.apply(read, replacing: full)
                }
            } while await wakeups.next() != nil
        }
    }

    /// The trust of `user` as last read; unverified while it has not been read.
    func trust(of user: UserId) -> PersonTrust {
        people[user] ?? .unverified
    }

    /// Follows `person` too (an open profile's, who may be in no shown conversation), read at once when not read yet.
    func follow(_ person: UserId) {
        guard person != user, extra.insert(person).inserted, people[person] == nil else {
            return
        }
        let room = room
        let user = user
        let readers = readers
        tasks.spawn { [weak self] in
            let read = await Self.read(room: room, besides: user, people: [person], extra: [], readers: readers)
            if let read {
                self?.apply(read, replacing: false)
            }
        }
    }

    /// Takes `read`: all of it, or merged over the people it did not read; tells the window when anything changed.
    private func apply(_ read: [UserId: PersonTrust], replacing: Bool) {
        let next = replacing ? read : people.merging(read) { _, new in new }
        guard next != people else {
            return
        }
        people = next
        changed()
    }

    /// Whether a commit's `changes` call for reading everyone: the room's members changed, or the account's own trust.
    nonisolated static func readsEveryone(_ changes: DirtySet, room: RoomId?) -> Bool {
        if let room, ChangeMatch.touches(changes, kinds: [.membership], room: room) {
            return true
        }
        return changes.scopes(of: .trust).contains(.account)
    }

    /// The people whose trust a commit's `changes` touched.
    nonisolated static func touchedPeople(_ changes: DirtySet) -> Set<UserId> {
        Set(
            changes.scopes(of: .trust).compactMap { scope -> UserId? in
                guard case .user(let user) = scope else {
                    return nil
                }
                return user
            })
    }

    /// The trust of `people` (everyone of `room` and `extra` when nil) in one snapshot; nil when the store cannot be read.
    nonisolated static func read(room: RoomId?, besides user: UserId, people: Set<UserId>?, extra: Set<UserId>, readers: ReaderPool) async
        -> [UserId: PersonTrust]?
    {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [UserId: PersonTrust] in
                var chosen = people ?? extra
                if people == nil, let room {
                    chosen.formUnion(try PeopleTrust.people(of: room, besides: user, in: snapshot))
                }
                chosen.remove(user)
                var read: [UserId: PersonTrust] = [:]
                for person in chosen {
                    read[person] = try PeopleTrust.person(person, in: snapshot)
                }
                return read
            }.value
        } catch {
            Log.ui.error("people's trust could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
