package import FabricCore
internal import FabricJSON
package import FabricRichText
package import FabricStore
package import FabricSync

/// The immutable, account-bound result of one inbox read. Only the requested groups resolve previews and names.
package struct ActivityPage: Sendable, Equatable {
    package let groups: [ActivityGroup]
    package let badge: ActivityBadge
    package let tabs: ActivityTabCounts
    package let more: ActivityCursor?
    package let matchingGroups: Int
}

/// Stable paging boundary. Sort ties use group and occurrence identity.
package struct ActivityCursor: Sendable, Equatable {
    package let time: Int64
    package let occurrence: String
    package let group: String
}

package struct ActivityGroup: Sendable, Equatable, Identifiable {
    package let id: String
    package let members: [String]
    package let unread: Int
    package let preview: ActivityPreview
    package let open: ActivityTarget
}

package enum ActivityTarget: Sendable, Equatable {
    case message(RoomId, EventId, thread: EventId?)
    case invitation(RoomId)
}

package struct ActivityPreview: Sendable, Equatable {
    package let target: ActivityTarget
    package let actor: UserId?
    package let actorLabel: SenderLabel?
    package let roomLabel: RoomDisplayName
    package let avatar: MxcUri?
    package let time: ServerInstant
    package let reasons: ActivityReasons
    package let message: MessagePreview
    package let reaction: String?
}

package struct ActivityTabCounts: Sendable, Equatable {
    package let directs: ActivityBadge
    package let mentions: ActivityBadge
    package let threads: ActivityBadge
}

/// Filter at member level before grouping. A nil scope allows all joined or invited rooms.
package struct ActivityQuery: Sendable, Equatable {
    package var types: ActivityReasons = []
    package var rooms: Set<RoomId>?
    package var unreadOnly = false
    package var cleared = false
    package var oldestFirst = false
    package var after: ActivityCursor?

    package init() {}
}

/// The account-store reader for Activity, shared by windows and rail. It never creates receipts or performs network work.
package struct ActivityInbox: Sendable {
    private let account: AccountKey
    private let user: UserId
    private let plaintext: any RelationPlaintextSource
    private let vocabulary: ProjectionVocabulary

    package init(account: AccountKey, user: UserId, plaintext: any RelationPlaintextSource, vocabulary: ProjectionVocabulary) {
        self.account = account
        self.user = user
        self.plaintext = plaintext
        self.vocabulary = vocabulary
    }

    /// A complete versioned page. The read runs in its caller's account-store pool.
    package func read(_ query: ActivityQuery, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityPage {
        let sources = try snapshot.query(ActivitySourcesRead.all, NoBindings()).first?.value ?? ActivitySources()
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let selection = try filter(query, visible: visible, in: snapshot)
        let counts = try Self.counts(sources: sources, visible: visible, in: snapshot)
        let groupRows = try snapshot.query(
            ActivityGroupQuery.page, Parameters(selection, query.oldestFirst ? 1 : 0, query.after?.time, query.after?.occurrence, query.after?.group))
        let builder = NotificationContentBuilder(account: account, user: user, storeTag: StoreTag(storeID: []), privacy: .full, vocabulary: vocabulary)
        var groups: [ActivityGroup] = []
        for row in groupRows.prefix(50) {
            let members = try snapshot.query(ActivityMembersQuery.group, Parameters(selection, row.group))
            guard let newest = members.first, let preview = try preview(newest, builder: builder, in: snapshot) else { continue }
            let earliestUnread = members.last { $0.unread }
            let target = try earliestUnread.flatMap { member throws(StoreFailure) in try target(for: member, in: snapshot) } ?? preview.target
            groups.append(ActivityGroup(id: row.group, members: members.map(\.id), unread: members.count { $0.unread }, preview: preview, open: target))
        }
        let cursor = groupRows.count > 50 ? groupRows[49].cursor : nil
        let matching = try snapshot.query(ActivityGroupCount.all, selection).first ?? 0
        return ActivityPage(groups: groups, badge: counts.0, tabs: counts.1, more: cursor, matchingGroups: Int(clamping: matching))
    }

    /// Current count and tabs without reading or constructing a single preview.
    package static func badge(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityBadge {
        let sources = try snapshot.query(ActivitySourcesRead.all, NoBindings()).first?.value ?? ActivitySources()
        let visible = try visibleReasons(sources: sources, in: snapshot)
        return try counts(sources: sources, visible: visible, in: snapshot).0
    }

    /// A frozen matching selection. Keys are captured from one reader version, even across a live input change.
    package func matching(_ query: ActivityQuery, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        let sources = try snapshot.query(ActivitySourcesRead.all, NoBindings()).first?.value ?? ActivitySources()
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let bindings = try filter(query, visible: visible, in: snapshot)
        return try snapshot.query(ActivityMatchingQuery.all, bindings)
    }

    /// Applies the same account-wide source visibility to unread counts, pages and frozen selections.
    private static func visibleReasons(sources: ActivitySources, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityReasons {
        var reasons = ActivityReasons(rawValue: Int64.max).visible(with: sources)
        if try InvitePermissionSetting.read(in: snapshot) == .blockAll { reasons.remove(.invitation) }
        return reasons
    }

    private static func counts(sources: ActivitySources, visible: ActivityReasons, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> (ActivityBadge, ActivityTabCounts)
    {
        let numbered = sources.countThreadReplies ? ActivityReasons.numbered : ActivityReasons.numbered.subtracting(.thread)
        let counts = try snapshot.query(
            ActivityBadgeQuery.all, Parameters(visible.rawValue, numbered.rawValue, ActivityReasons.direct.rawValue, ActivityReasons.mentions.rawValue,
                                                ActivityReasons.thread.rawValue)).first
        return (counts?.badge ?? .none,
                ActivityTabCounts(directs: counts?.directs ?? .none, mentions: counts?.mentions ?? .none, threads: counts?.threads ?? .none))
    }

    private func filter(_ query: ActivityQuery, visible: ActivityReasons, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityFilterBindings {
        var scoped: [String] = []
        if let rooms = query.rooms {
            for room in rooms {
                if case .interned(let nid) = try snapshot.lookup(room) { scoped.append(String(nid.value)) }
            }
        }
        let scope = query.rooms == nil ? nil : "[\(scoped.joined(separator: ","))]"
        return Parameters(visible.rawValue, query.types.rawValue, query.cleared ? 1 : 0, query.unreadOnly && !query.cleared ? 1 : 0, scope)
    }

    private func target(for member: ActivityMember, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityTarget? {
        guard case .interned(let room) = try snapshot.identifier(of: member.room) else { return nil }
        if member.reasons.contains(.invitation) { return .invitation(room) }
        guard let nid = member.target, case .interned(let event) = try snapshot.identifier(of: nid) else { return nil }
        let root: EventId?
        if let rootNid = member.root, case .interned(let rootId) = try snapshot.identifier(of: rootNid) { root = rootId } else { root = nil }
        return .message(room, event, thread: root)
    }

    private func preview(
        _ row: ActivityMember, builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityPreview? {
        guard let target = try target(for: row, in: snapshot),
            case .interned(let room) = try snapshot.identifier(of: row.room)
        else { return nil }
        let name = try RoomSummaryRead.storedDisplayName(of: room, in: snapshot) ?? .roomId(room)
        var actor: UserId?
        var avatar: MxcUri?
        var label: SenderLabel?
        if let nid = row.actor, case .interned(let user) = try snapshot.identifier(of: nid) {
            actor = user
            avatar = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
            switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
            case .named(let named): label = .name(named)
            case .notNamed: label = .userId(user)
            }
        }
        let message = try message(target, builder: builder, in: snapshot)
        return ActivityPreview(target: target, actor: actor, actorLabel: label, roomLabel: name, avatar: avatar,
                               time: ServerInstant(milliseconds: row.time), reasons: row.reasons, message: message, reaction: row.reaction)
    }

    private func message(
        _ target: ActivityTarget, builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> MessagePreview {
        guard case .message(_, let event, _) = target,
            case .interned(let reference) = try snapshot.lookup(event),
            let original = try snapshot.query(StoredEventQuery.byNid, reference.nid).first
        else { return .hidden }
        let used: EventNid
        let edited: Bool
        if let edit = try snapshot.query(EffectiveEditQuery.ofEvent, reference.nid).first?.edit {
            used = edit
            edited = true
        } else {
            used = reference.nid
            edited = false
        }
        let raw = if edited { try snapshot.query(StoredEventQuery.byNid, used).first } else { Optional(original) }
        guard let raw, raw.redaction != .redacted else { return .hidden }
        if original.type == "m.room.encrypted" || raw.type == "m.room.encrypted" {
            let trust = try SenderDeviceTrust.read(account: account, in: snapshot)
            guard try trust.latest(event, in: snapshot)?.unverifiedDevice == false else { return .hidden }
        }
        let content: JSONView?
        let type: String
        if raw.type == "m.room.encrypted" {
            guard case .decrypted(let decoded) = try plaintext.plaintext(of: used, in: snapshot) else { return .hidden }
            type = decoded.type
            content = try? decoded.content.document().root
        } else {
            type = raw.type
            content = raw.envelope?.root["content"]
        }
        return builder.preview(type: type, content: edited ? content?["m.new_content"] : content)
    }
}
