package import FabricCore
package import FabricStore
internal import FabricSync

/// A local source preference. Each write changes one field so two pending switches can't replace each other.
package enum ActivitySourcePreference: String, Sendable, CaseIterable, Equatable {
    case directMessages
    case roomPosts
    case countThreadReplies

    package func value(in sources: ActivitySources) -> Bool {
        switch self {
        case .directMessages: sources.directMessages
        case .roomPosts: sources.roomPosts
        case .countThreadReplies: sources.countThreadReplies
        }
    }
}

package enum ActivityPreferences {
    package static func sources(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivitySources {
        try snapshot.query(ActivityPageSQL.sources, NoBindings()).first?.value ?? ActivitySources()
    }

    package static func set(_ preference: ActivitySourcePreference, to value: Bool, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(activitySourceWrite, Parameters(preference.rawValue, value ? 1 : 0), effect: .changes([.activityInbox: [.account]]))
    }

    /// An explicit choice takes priority over the room's own push-rule override, when it has one.
    package static func room(
        _ room: RoomId, defaultPosts: Bool, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityRoomPreferences {
        guard case .interned(let nid) = try snapshot.lookup(room) else { return ActivityRoomPreferences(allPosts: defaultPosts, everyThread: false) }
        let interest = try snapshot.query(ActivityRoomInterestRead(), nid).first
        return ActivityRoomPreferences(allPosts: interest?.allPosts ?? defaultPosts, everyThread: interest?.everyThread ?? false)
    }

    package static func setRoom(
        _ room: RoomId, preference: ActivityRoomPreference, to value: Bool, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room),
            try TimelineReads.meta(of: nid, in: txn)?.membership == .joined
        else { return }
        try txn.execute(
            activityRoomPreferenceWrite, Parameters(nid, preference.rawValue, value ? 1 : 0),
            effect: .changes([.activityInbox: [.room(room)]]))
    }

    /// Resolves the current inherited or explicit choice for a visible root on this account, a deleted root kept for its
    /// replies included, whose menu still offers it as Slack's does.
    package static func follows(
        _ root: EventId, in room: RoomId, by user: UserId, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> Bool? {
        guard case .interned(let reference) = try snapshot.lookup(root), case .interned(let nid) = try snapshot.lookup(room),
            reference.container == nid, case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot), meta.ownMembership == .joined,
            let event = try snapshot.query(LedgerEventSQL.eventByNid, reference.nid).first
        else { return nil }
        let state = try snapshot.query(ActivityThreadRead(), Parameters(nid, reference.nid)).first
        switch state?.follow ?? .inherit {
        case .followed: return true
        case .off: return false
        case .inherit:
            if state?.participation != nil { return true }
            if case .interned(let own) = try snapshot.lookup(user), own == event.sender { return true }
            if try snapshot.query(ActivityRoomInterestRead(), nid).first?.everyThread == true { return true }
            guard try EventReads.isDirect(room: nid, in: snapshot) else { return false }
            return try RoomPushFacts.joinedCount(room: nid, coverage: meta.memberCoverage, in: snapshot) == .known(2)
        }
    }

    package static func setFollow(
        _ follow: ActivityPost.ThreadFollow, root: EventId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .interned(let reference) = try txn.lookup(root), case .interned(let nid) = try txn.lookup(room),
            reference.container == nid, try TimelineReads.meta(of: nid, in: txn)?.membership == .joined
        else { return }
        let effect = StatementEffect.changes([.activityInbox: [.thread(room, root: root)]])
        switch follow {
        case .inherit:
            try txn.execute(activityFollowRemoval, Parameters(nid, reference.nid), effect: effect)
        case .followed, .off:
            try txn.execute(activityFollowWrite, Parameters(nid, reference.nid, follow == .followed ? 1 : 0), effect: effect)
        }
    }
}

package enum ActivityRoomPreference: String, Sendable, Equatable {
    case allPosts
    case everyThread
}

package struct ActivityRoomPreferences: Sendable, Equatable {
    package let allPosts: Bool
    package let everyThread: Bool
}

/// Update one Activity source setting without overwriting the other choices.
private let activitySourceWrite: some StoreStatement<Parameters<String, Int>> = NotifyModule.statement(
    """
    INSERT INTO activity_sources (id, direct, room_posts, reminders, suggestions, count_thread)
      VALUES (1, CASE WHEN ?1 = 'directMessages' THEN ?2 ELSE 1 END,
                 CASE WHEN ?1 = 'roomPosts' THEN ?2 ELSE 1 END, 1, 0,
                 CASE WHEN ?1 = 'countThreadReplies' THEN ?2 ELSE 1 END)
    ON CONFLICT(id) DO UPDATE SET
      direct = CASE WHEN ?1 = 'directMessages' THEN ?2 ELSE direct END,
      room_posts = CASE WHEN ?1 = 'roomPosts' THEN ?2 ELSE room_posts END,
      count_thread = CASE WHEN ?1 = 'countThreadReplies' THEN ?2 ELSE count_thread END
    """
)

/// Update one of the room's post and thread overrides, preserving the other.
private let activityRoomPreferenceWrite: some StoreStatement<Parameters<RoomNid, String, Int>> = NotifyModule.statement(
    """
    INSERT INTO activity_room_interest (room_nid, all_posts, every_thread)
      VALUES (?1, CASE WHEN ?2 = 'allPosts' THEN ?3 END, CASE WHEN ?2 = 'everyThread' THEN ?3 END)
    ON CONFLICT(room_nid) DO UPDATE SET
      all_posts = CASE WHEN ?2 = 'allPosts' THEN ?3 ELSE all_posts END,
      every_thread = CASE WHEN ?2 = 'everyThread' THEN ?3 ELSE every_thread END
    """
)

/// Set an explicit follow preference for one thread in a room.
private let activityFollowWrite: some StoreStatement<Parameters<RoomNid, EventNid, Int>> = NotifyModule.statement(
    """
    INSERT INTO activity_thread_follow (room_nid, root_nid, setting) VALUES (?1, ?2, ?3)
    ON CONFLICT(room_nid, root_nid) DO UPDATE SET setting = excluded.setting
    """
)

/// Remove the thread override so the room preference applies again.
private let activityFollowRemoval: some StoreStatement<Parameters<RoomNid, EventNid>> = NotifyModule.statement(
    "DELETE FROM activity_thread_follow WHERE room_nid = ?1 AND root_nid = ?2"
)
