package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
package import FabricRichText
package import FabricStore
package import FabricSync

package struct ActivityFrozenSelection: Sendable {
    package var members: [String: Set<String>] = [:]
    package var unreadGroups: Set<String> = []
}

/// The immutable, account-bound result of one inbox read. Only the requested groups resolve previews and names.
package struct ActivityPage: Sendable, Equatable {
    /// Last visible store commit, used to fence a later bulk selection to this publication.
    package let commit: CommitSeq
    package let groups: [ActivityGroup]
    package let badge: ActivityBadge
    package let tabs: ActivityTabCounts
    package let more: ActivityCursor?
    package let matchingGroups: Int
}

/// Counts depend on the account snapshot and saved scopes, never the text or page being searched.
/// Retain no message previews, sender names, or row membership across searches.
package struct ActivityBadgeSnapshot: Sendable {
    fileprivate let account: AccountKey
    fileprivate let version: StoreVersion
    fileprivate let views: [ActivitySavedView]
    package let all: ActivityBadge
    package let tabs: ActivityTabCounts
    package let saved: [String: ActivityBadge]
}

/// Stable paging boundary. Sort ties use group and occurrence identity.
package struct ActivityCursor: Sendable, Equatable {
    package let time: Int64
    package let occurrence: String
    package let group: String

    /// Matches SQLite's binary cursor ordering even when a member ID contains non-ASCII text.
    fileprivate func precedes(_ other: Self) -> Bool {
        if time != other.time { return time < other.time }
        if occurrence != other.occurrence { return occurrence.utf8.lexicographicallyPrecedes(other.occurrence.utf8) }
        return group.utf8.lexicographicallyPrecedes(other.group.utf8)
    }
}

package struct ActivityGroup: Sendable, Equatable, Identifiable {
    package let id: String
    package let members: [String]
    package let unread: Int
    package let preview: ActivityPreview
    package let open: ActivityTarget
    /// The current room summary, independent of the notification sources enabled in this view.
    package let isDirect: Bool
    package let isOneToOne: Bool
    /// Recent messages in the same DM, oldest first. The newest
    /// preview still owns its target, timestamp, mentions and reply state.
    package let precedingText: [UserText]
    /// The newest visible message is the one described by the preview.
    package enum Reply: Sendable, Equatable { case none, earlier, latest, wroteLast }
    package let reply: Reply
}

package enum ActivityTarget: Sendable, Equatable {
    case message(RoomId, EventId, thread: EventId?)
    case invitation(RoomId)
    /// The invitation has ended and the account has no source it can still open.
    case invitationUnavailable
}

/// The retained result of this occurrence's invitation transition.
package enum ActivityInvitationOutcome: Int64, Sendable, PersistedCode {
    /// An invitation still requiring a response, or the default value on another source.
    case pending = 0
    /// The account accepted and joined the room.
    case joined = 1
    case declined = 2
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
    /// A short line from the start of this discussion, resolved only for the in-app inbox.
    package let threadSubject: UserText?
    /// Where the message's text draws its person and room pills, in UTF-16 offsets.
    package let pills: [ActivityPreviewPill]
    package let reaction: String?
    /// Changes only after this invitation was accepted or declined.
    package let invitation: ActivityInvitationOutcome
}

/// A pill's range in the preview and its relationship to the inbox's account.
package struct ActivityPreviewPill: Sendable, Equatable {
    package let range: Range<Int>
    package let isOwnMention: Bool
    package let target: MentionTarget
}

package struct ActivityTabCounts: Sendable, Equatable {
    package let directs: ActivityBadge
    package let mentions: ActivityBadge
    package let threads: ActivityBadge
}

/// Sender classification is independent of the reasons an occurrence matched.
package enum ActivitySenderFilter: Int64, Sendable, CaseIterable {
    /// Allows both human and automated occurrences.
    case all = 0
    /// Excludes occurrences classified as automated.
    case people = 1
    /// Requires an automated source reason.
    case apps = 2
}

/// Filter at member level before grouping. A nil scope allows all joined or invited rooms.
package struct ActivityQuery: Sendable, Equatable {
    package var types: ActivityReasons = []
    package var rooms: Set<RoomId>?
    /// Live scope choices are alternatives within this dimension and intersect the fixed room predicate.
    package var scopes: Set<ActivityScope> = []
    /// A sender predicate applied before occurrences are grouped.
    package var senders = ActivitySenderFilter.all
    /// Restricts senders to people in the account’s favourite direct conversations.
    package var vipOnly = false
    package var unreadOnly = false
    /// Occurrences opened during this visit to Unreads. They stay visible
    /// beside the conversation, subject to the same visibility and filters.
    package var reading: Set<String> = []
    package var cleared = false
    package var oldestFirst = false
    package var after: ActivityCursor?

    package init() {}
}

/// A local presentation predicate over the same accessibility-safe content used by the feed.
package typealias ActivitySearchPredicate = @Sendable (ActivityPreview) -> Bool

/// The account-store reader for Activity, shared by windows and rail. It never creates receipts or performs network work.
package struct ActivityInbox: Sendable {
    private let account: AccountKey
    private let user: UserId
    private let plaintext: any EventPlaintextSource
    private let vocabulary: ProjectionVocabulary

    package init(account: AccountKey, user: UserId, plaintext: any EventPlaintextSource, vocabulary: ProjectionVocabulary) {
        self.account = account
        self.user = user
        self.plaintext = plaintext
        self.vocabulary = vocabulary
    }

    /// A complete versioned page. The read runs in its caller's account-store pool.
    package func read(
        _ query: ActivityQuery, matching search: ActivitySearchPredicate? = nil, keepingAtLeast loaded: Int = 0,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityPage {
        try page(query, matching: search, keepingAtLeast: loaded, counts: nil, in: snapshot)
    }

    /// Reuse only the counts from the same account, generation and commit. Any changed saved definition
    /// also invalidates the counts, even if the caller supplied the new definition locally.
    package func read(
        _ query: ActivityQuery, matching search: ActivitySearchPredicate? = nil, keepingAtLeast loaded: Int = 0,
        views: [ActivitySavedView], reusing previous: ActivityBadgeSnapshot?, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (page: ActivityPage, badges: ActivityBadgeSnapshot) {
        if let previous, previous.account == account, previous.version == snapshot.version, previous.views == views {
            let result = try page(query, matching: search, keepingAtLeast: loaded, counts: (previous.all, previous.tabs), in: snapshot)
            return (result, previous)
        }
        let result = try read(query, matching: search, keepingAtLeast: loaded, in: snapshot)
        let counts = try badges(for: views, in: snapshot)
        return (result, ActivityBadgeSnapshot(account: account, version: snapshot.version, views: views,
                                              all: result.badge, tabs: result.tabs, saved: counts))
    }

    private func page(
        _ query: ActivityQuery, matching search: ActivitySearchPredicate?, keepingAtLeast loaded: Int,
        counts prior: (ActivityBadge, ActivityTabCounts)?, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityPage {
        let limit = max(50, loaded)
        let sources = try snapshot.query(ActivityPageSQL.sources, NoBindings()).first?.value ?? ActivitySources()
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let selection = try filter(query, visible: visible, in: snapshot)
        let counts = if let prior { prior } else { try Self.counts(sources: sources, visible: visible, in: snapshot) }
        if let search {
            return try searchPage(query, matching: search, selection: selection, counts: counts, limit: limit, in: snapshot)
        }
        let groupRows = try snapshot.query(
            ActivityPageSQL.groups, Parameters(selection, query.oldestFirst ? 1 : 0, query.after?.time, query.after?.occurrence, query.after?.group,
                                                limit + 1))
        let builder = previewBuilder
        var groups: [ActivityGroup] = []
        for row in groupRows.prefix(limit) {
            let members = try snapshot.query(ActivityPageSQL.members, Parameters(selection, row.group))
            if let group = try group(row.group, members: members, builder: builder, in: snapshot) { groups.append(group) }
        }
        let cursor = groupRows.count > limit ? groupRows[limit - 1].cursor : nil
        let matching: Int64
        if let row = groupRows.first {
            matching = row.matchingGroups
        } else if query.after != nil {
            // An exhausted page has no row to carry the total. Earlier groups may still exist.
            matching = try snapshot.query(ActivityPageSQL.groupCount, selection).first ?? 0
        } else {
            matching = 0
        }
        return ActivityPage(commit: snapshot.version.commitSeq, groups: groups, badge: counts.0, tabs: counts.1, more: cursor,
                            matchingGroups: Int(clamping: matching))
    }

    /// Current count and tabs without reading or constructing a single preview.
    package static func badge(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityBadge {
        let sources = try snapshot.query(ActivityPageSQL.sources, NoBindings()).first?.value ?? ActivitySources()
        let visible = try visibleReasons(sources: sources, in: snapshot)
        return try counts(sources: sources, visible: visible, in: snapshot).0
    }

    /// Applies each visible saved definition to all unread occurrences, independent of the open tab's search or page.
    package func badges(for views: [ActivitySavedView], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String: ActivityBadge] {
        guard !views.isEmpty else { return [:] }
        let sources = try ActivityPreferences.sources(in: snapshot)
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let numbered = sources.countThreadReplies ? ActivityReasons.numbered : ActivityReasons.numbered.subtracting(.thread)
        var badges: [String: ActivityBadge] = [:]
        for view in views where !view.hidden && !view.query.cleared {
            var query = view.query
            query.unreadOnly = true
            let bindings = try filter(query, visible: visible, in: snapshot)
            let result = try snapshot.query(ActivityPageSQL.savedBadge, Parameters(bindings, numbered.rawValue, ActivityReasons.thread.rawValue)).first
            badges[view.id] = result?.badge ?? ActivityBadge.none
        }
        return badges
    }

    /// Reads separate previews only for the cleared members of the group the user chose.
    package func clearedMembers(
        of group: ActivityGroup, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [(String, ActivityPreview)] {
        let sources = try ActivityPreferences.sources(in: snapshot)
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let bindings: ActivityFilterBindings = Parameters(visible.rawValue, 0, 1, nil, nil, 0, nil)
        let requested = Set(group.members)
        let rows = try snapshot.query(ActivityPageSQL.members, Parameters(bindings, group.id))
        let builder = previewBuilder
        var members: [(String, ActivityPreview)] = []
        for member in rows where requested.contains(member.id) {
            if let preview = try preview(member, builder: builder, in: snapshot) { members.append((member.id, preview)) }
        }
        return members
    }

    /// A frozen matching selection. Keys are captured from one reader version, even across a live input change.
    package func matching(
        _ query: ActivityQuery, search: ActivitySearchPredicate? = nil, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [String] {
        try freeze(query, matching: search, in: snapshot).values.flatMap { $0 }
    }

    /// Captures stable member IDs keyed by group. A delayed read cannot select occurrences first observed after the
    /// feed revision the user acted on. A group may subsequently gain new members without changing this selection.
    package func freeze(
        _ query: ActivityQuery, through published: CommitSeq? = nil, matching search: ActivitySearchPredicate? = nil,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [String: Set<String>] {
        try frozenSelection(query, through: published, matching: search, in: snapshot).members
    }

    /// Captures the unread state together with the occurrence IDs, including groups beyond the displayed page.
    package func frozenSelection(
        _ query: ActivityQuery, through published: CommitSeq? = nil, matching search: ActivitySearchPredicate? = nil,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityFrozenSelection {
        let sources = try snapshot.query(ActivityPageSQL.sources, NoBindings()).first?.value ?? ActivitySources()
        let visible = try Self.visibleReasons(sources: sources, in: snapshot)
        let bindings = try filter(query, visible: visible, in: snapshot)
        if let search {
            let groups = try searchMatches(search, selection: bindings, through: published, in: snapshot)
            return ActivityFrozenSelection(members: Dictionary(uniqueKeysWithValues: groups.map { ($0.id, Set($0.members.map(\.id))) }),
                                           unreadGroups: Set(groups.filter { $0.members.contains(where: \.unread) }.map(\.id)))
        }
        var selection = ActivityFrozenSelection()
        for member in try snapshot.query(ActivityPageSQL.matching, Parameters(bindings, published?.value)) {
            selection.members[member.group, default: []].insert(member.id)
            if member.unread { selection.unreadGroups.insert(member.group) }
        }
        return selection
    }

    /// Pages only after each occurrence matches, so a newer nonmatching member cannot hide an older match.
    private func searchPage(
        _ query: ActivityQuery, matching search: ActivitySearchPredicate, selection: ActivityFilterBindings,
        counts: (ActivityBadge, ActivityTabCounts), limit: Int, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityPage {
        let found = try searchMatches(search, selection: selection, in: snapshot)
        let sorted = query.oldestFirst ? Array(found.reversed()) : found
        let remaining = sorted.lazy.filter { group in
            guard let after = query.after else { return true }
            return query.oldestFirst ? after.precedes(group.cursor) : group.cursor.precedes(after)
        }.prefix(limit + 1)
        let builder = previewBuilder
        var groups: [ActivityGroup] = []
        var cursor: ActivityCursor?
        for match in remaining {
            if groups.count == limit {
                return ActivityPage(commit: snapshot.version.commitSeq, groups: groups, badge: counts.0, tabs: counts.1, more: cursor,
                                    matchingGroups: found.count)
            }
            if let group = try group(match.id, members: match.members, builder: builder, in: snapshot) {
                groups.append(group)
                cursor = match.cursor
            }
        }
        return ActivityPage(commit: snapshot.version.commitSeq, groups: groups, badge: counts.0, tabs: counts.1, more: nil,
                            matchingGroups: found.count)
    }

    /// Scans only authorized stored occurrences. A canceled read is discarded by its caller and releases the reader.
    private func searchMatches(
        _ search: ActivitySearchPredicate, selection: ActivityFilterBindings, through published: CommitSeq? = nil,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [ActivitySearchGroup] {
        guard !Task.isCancelled else { return [] }
        let builder = previewBuilder
        var positions: [String: Int] = [:]
        var groups: [ActivitySearchGroup] = []
        let labels = ActivitySearchLabels()
        // Cap the extra message bytes at one MiB. Resume on the time/ID index so a
        // cancelled search stops after at most one batch even on a large account.
        let batch = 256
        var time = Int64.max
        var occurrence: String?
        while !Task.isCancelled {
            let candidates = try snapshot.query(ActivityPageSQL.searchCandidates, Parameters(selection, published?.value, time, occurrence, batch))
            for candidate in candidates {
                if Task.isCancelled { return [] }
                let member = candidate.member
                guard let preview = try preview(member, builder: builder, searchLabels: labels, plainMessage: candidate.plainMessage,
                                                in: snapshot), search(preview) else { continue }
                if let index = positions[candidate.group] {
                    groups[index].members.append(member)
                } else {
                    positions[candidate.group] = groups.count
                    let cursor = ActivityCursor(time: member.time, occurrence: member.id, group: candidate.group)
                    groups.append(ActivitySearchGroup(id: candidate.group, cursor: cursor, members: [member]))
                }
            }
            guard candidates.count == batch, let last = candidates.last else { break }
            labels.subjects.removeAll(keepingCapacity: true)
            time = last.member.time
            occurrence = last.member.id
        }
        return groups
    }

    /// Resolves avatars and presentation for the visible page, rather than for every searchable result.
    private var previewBuilder: NotificationContentBuilder {
        NotificationContentBuilder(account: account, user: user, storeTag: StoreTag(storeID: []), privacy: .full, vocabulary: vocabulary)
    }

    /// Builds one row from the members selected by this query, and opens its earliest unread eligible source.
    private func group(
        _ id: String, members: [ActivityMember], builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityGroup? {
        guard let newest = members.first, let preview = try preview(newest, builder: builder, in: snapshot) else { return nil }
        let open: ActivityTarget
        if let firstUnread = members.last(where: { $0.unread }), firstUnread.id != newest.id {
            open = try target(for: firstUnread, in: snapshot) ?? preview.target
        } else {
            open = preview.target
        }
        let ids = members.map(\.id)
        let isDirect: Bool
        let isOneToOne: Bool
        if case .message(let room, _, _) = open, case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) {
            isDirect = summary.directness == .direct
            isOneToOne = if isDirect { try NotificationRulesReading.joinedCount(of: room, in: snapshot) == .known(2) } else { false }
        } else {
            isDirect = false
            isOneToOne = false
        }
        var preceding: [UserText] = []
        let directMessage: EventNid?
        if isOneToOne, newest.actor != nil, preview.reasons.contains(.direct), preview.reaction == nil,
           case .message(_, _, nil) = preview.target {
            directMessage = newest.target
        } else {
            directMessage = nil
        }
        if directMessage != nil, members.count > 1, case .text = preview.message,
            case .message(let room, let latest, _) = preview.target {
            // “Thanks!” should not replace the question it followed. Stay
            // inside this query's visible members and use the same checked
            // content as the latest message, including edits and redactions.
            let adjacent = try TranscriptRules.before(latest, in: snapshot)
            for (prior, id) in zip(members.dropFirst(), adjacent) {
                guard prior.room == newest.room, prior.actor == newest.actor,
                      prior.reasons.contains(.direct), prior.reaction == nil,
                      let source = try target(for: prior, in: snapshot), case .message(room, id, nil) = source,
                      case .text(let text) = try message(source, member: prior, plainMessage: nil, builder: builder, in: snapshot).message,
                      text != UserText("") else { break }
                preceding.append(text)
            }
        }
        return ActivityGroup(id: id, members: ids, unread: members.count { $0.unread }, preview: preview, open: open,
                             isDirect: isDirect, isOneToOne: isOneToOne, precedingText: preceding.reversed(),
                             reply: try ActivityReply.status(newestFirst: ids, directMessage: directMessage, snapshot: snapshot))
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
            ActivityPageSQL.badge, Parameters(visible.rawValue, numbered.rawValue, ActivityReasons.direct.rawValue, ActivityReasons.mentions.rawValue,
                                                ActivityReasons.thread.rawValue)).first
        return (counts?.badge ?? .none,
                ActivityTabCounts(directs: counts?.directs ?? .none, mentions: counts?.mentions ?? .none, threads: counts?.threads ?? .none))
    }

    private func filter(_ query: ActivityQuery, visible: ActivityReasons, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityFilterBindings {
        var fixed: Set<RoomNid>?
        if let rooms = query.rooms {
            var found: Set<RoomNid> = []
            for room in rooms {
                if case .interned(let nid) = try snapshot.lookup(room) { found.insert(nid) }
            }
            fixed = found
        }
        var scoped: Set<RoomNid>?
        if !query.scopes.isEmpty {
            var found: Set<RoomNid> = []
            for scope in query.scopes { try found.formUnion(scope.rooms(in: snapshot)) }
            scoped = found
        }
        let matched: Set<RoomNid>?
        if let fixed, let scoped { matched = fixed.intersection(scoped) }
        else { matched = fixed ?? scoped }
        let scope = matched.map { values in
            "[\(values.map { String($0.value) }.sorted().joined(separator: ","))]"
        }
        let vipUsers = query.vipOnly ? try snapshot.query(ActivityPageSQL.vips, ListSection.favourites.rawValue) : nil
        let actors = vipUsers.map { "[" + $0.map(String.init).joined(separator: ",") + "]" }
        let appRoles = ActivityReasons([.app, .reminder]).rawValue
        let senderMask: Int64 = switch query.senders {
        case .all: 0
        case .people: -appRoles
        case .apps: appRoles
        }
        let reading = query.unreadOnly && !query.cleared
            ? String(decoding: JSONValue.array(query.reading.sorted().map(JSONValue.string)).encoded(), as: UTF8.self) : nil
        return Parameters(visible.rawValue, query.types.rawValue, query.cleared ? 1 : 0, reading, scope, senderMask, actors)
    }

    private func target(
        for member: ActivityMember, searchLabels: ActivitySearchLabels? = nil, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityTarget? {
        let room: RoomId
        if let known = searchLabels?.roomIDs[member.room] {
            room = known
        } else {
            guard case .interned(let id) = try snapshot.identifier(of: member.room) else { return nil }
            room = id
            searchLabels?.roomIDs[member.room] = id
        }
        if member.reasons.contains(.invitation) {
            switch member.invitation {
            case .pending: return .invitation(room)
            case .declined: return .invitationUnavailable
            case .joined:
                guard case .known(let meta) = try RoomMetaStore.presence(of: member.room, in: snapshot), meta.ownMembership == .joined else {
                    return .invitationUnavailable
                }
                return .invitation(room)
            }
        }
        let event: EventId
        if let source = member.source {
            event = source.event
        } else {
            guard let nid = member.target, case .interned(let id) = try snapshot.identifier(of: nid) else { return nil }
            event = id
        }
        let root: EventId?
        if let rootNid = member.root, case .interned(let rootId) = try snapshot.identifier(of: rootNid) {
            root = rootId
        } else if member.reasons.contains(.otherHighlight), let target = member.target,
            case .thread(let parent) = try RelationsRead.threadAssignment(of: target, in: snapshot),
            case .interned(let ref) = try snapshot.lookup(parent), ref.container == member.room {
            // A history import runs before the relations index assigns the reply to its thread.
            root = parent
        } else {
            root = nil
        }
        return .message(room, event, thread: root)
    }

    private func preview(
        _ row: ActivityMember, builder: NotificationContentBuilder, searchLabels: ActivitySearchLabels? = nil, plainMessage: [UInt8]? = nil,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ActivityPreview? {
        guard let target = try target(for: row, searchLabels: searchLabels, in: snapshot) else { return nil }
        let name: RoomDisplayName
        var actor: UserId?
        var avatar: MxcUri?
        var label: SenderLabel?
        switch target {
        case .invitationUnavailable:
            name = .empty(formerMembers: [])
        case .invitation(let room), .message(let room, _, _):
            if let known = searchLabels?.rooms[row.room] {
                name = known
            } else {
                name = try RoomSummaryRead.storedDisplayName(of: room, in: snapshot) ?? .roomId(room)
                searchLabels?.rooms[row.room] = name
            }
            if let nid = row.actor {
                if let known = searchLabels?.actors[row.room]?[nid] {
                    (actor, label) = known
                } else if case .interned(let user) = try snapshot.identifier(of: nid) {
                    actor = user
                    var sender = SenderLabel.userId(user)
                    if case .invitation = target, row.invitation == .pending {
                        // Invites have stripped state, not a joined member list. Never
                        // borrow a profile from a different inviter or a lookalike.
                        let facts = RoomFacts(account: self.user)
                        if let person = try facts.invitingPerson(of: room, in: snapshot), person.user == user {
                            let standing = try facts.standing(of: person, in: snapshot)
                            if standing.resembles == nil {
                                if let name = person.name { sender = .name(UserText(name)) }
                                if standing.sharesConversation, searchLabels == nil { avatar = person.avatar }
                            }
                        }
                    } else {
                        if searchLabels == nil { avatar = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot) }
                        if case .named(let name) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                            sender = .name(name)
                        }
                    }
                    label = sender
                    searchLabels?.actors[row.room, default: [:]][nid] = (user, sender)
                }
            }
        }
        let (message, pills) = try message(target, member: row, plainMessage: plainMessage, builder: builder, in: snapshot)
        var subject: UserText?
        if case .message(_, let event, let root?) = target, event != root, message != .hidden,
           case .interned(let ref) = try snapshot.lookup(root), ref.container == row.room {
            if let known = searchLabels?.subjects[ref.nid] {
                subject = known
            } else {
                subject = try threadSubject(ref, builder: builder, in: snapshot)
                searchLabels?.subjects[ref.nid] = subject
            }
        }
        return ActivityPreview(target: target, actor: actor, actorLabel: label, roomLabel: name, avatar: avatar,
                               time: ServerInstant(milliseconds: row.time), reasons: row.reasons, message: message, threadSubject: subject, pills: pills,
                               reaction: row.reaction, invitation: row.invitation)
    }

    private func message(
        _ target: ActivityTarget, member: ActivityMember, plainMessage: [UInt8]?, builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (message: MessagePreview, pills: [ActivityPreviewPill]) {
        guard case .message(let room, _, _) = target, let event = member.target else { return (.hidden, []) }
        if let plainMessage {
            let content = (try? JSONDocument.parse(plainMessage))?.root["content"]
            return try render(type: "m.room.message", content: content, room: room, builder: builder, in: snapshot)
        }
        guard let original = try snapshot.query(LedgerEventSQL.eventByNid, event).first,
            original.redaction != .redacted
        else { return (.hidden, []) }
        let edit: EventNid?
        if let source = member.source {
            edit = source.edit
        } else {
            edit = try snapshot.query(LedgerEventSQL.effectiveEdit, event).first?.edit
        }
        guard let (type, content) = try currentContent(original, edit: edit, in: snapshot) else { return (.hidden, []) }
        return try render(type: type, content: content, room: room, builder: builder, in: snapshot)
    }

    /// A short reply such as “yes” needs its question. Never fetch a missing root
    /// or borrow the reply's permission to display its author's words.
    private func threadSubject(
        _ ref: EventReference, builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> UserText? {
        guard let event = try snapshot.query(LedgerEventSQL.eventByNid, ref.nid).first,
              event.room == ref.container, event.stateKey == nil, event.redaction == .none,
              case .interned(let author) = try snapshot.identifier(of: event.sender),
              try !IgnoredUsersReading.contains(author, in: snapshot) else { return nil }
        let edit = try snapshot.query(LedgerEventSQL.effectiveEdit, ref.nid).first?.edit
        guard let (type, content) = try currentContent(event, edit: edit, in: snapshot), type == "m.room.message",
              let content, let message = try? RoomMessageContent(json: content) else { return nil }
        switch message.kind {
        case .text, .notice, .emote:
            let words = PlainProjection.text(of: RichContent.document(for: message), for: .notification(builder.vocabulary), names: NoMentionNames())
            return words == UserText("") ? nil : PlainProjection.line(of: words, limit: 84)
        default: return nil
        }
    }

    private func currentContent(
        _ original: StoredEvent, edit: EventNid?, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (String, JSONView?)? {
        let event = original.nid
        let used = edit ?? event
        let edited = edit != nil
        let raw = if edited { try snapshot.query(LedgerEventSQL.eventByNid, used).first } else { Optional(original) }
        guard let raw, raw.redaction == .none, raw.room == original.room, raw.sender == original.sender else { return nil }
        // An edit can change the preview only while the original message is also readable.
        if edited, original.type == "m.room.encrypted" {
            guard try plaintext.plaintext(of: event, in: snapshot).payload != nil else { return nil }
        }
        let content: JSONView?
        let type: String
        if raw.type == "m.room.encrypted" {
            // The decryption reader applies the current sender checks, as it does for the conversation.
            guard let decoded = try plaintext.plaintext(of: used, in: snapshot).payload else { return nil }
            type = decoded.type
            content = try? decoded.content.document().root
        } else {
            type = raw.type
            content = raw.envelope?.root["content"]
        }
        return (type, edited ? content?["m.new_content"] : content)
    }

    private func render(
        type: String, content shown: JSONView?, room: RoomId, builder: NotificationContentBuilder, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (message: MessagePreview, pills: [ActivityPreviewPill]) {
        guard type == "m.room.message", let shown, let message = try? RoomMessageContent(json: shown) else {
            let names = ActivityPills.Names(people: [], names: [:], rooms: [:], own: user)
            return ActivityPills.split(builder.preview(type: type, content: shown), names: names)
        }
        // Names, room links and the preview all describe the same checked, effective message.
        let document = RichContent.document(for: message)
        // The pills read the names the conversation's rows give their people, as a notification's do; a person this Mac
        // holds nothing of reads as their user ID.
        var mentioned: [String: UserText] = [:]
        let people = Array(MentionExtractor.mentions(in: document).users.prefix(16))
        for person in people {
            if case .named(let name) = try RoomSummaryRead.memberName(of: person, in: room, snapshot: snapshot), name != UserText(person.rawValue) {
                mentioned[person.rawValue] = name
            }
        }
        // A room's pill reads its name after "#", as the transcript's does.
        var rooms: [MentionTarget: UserText] = [:]
        for target in NotificationContentBuilder.mentionedRooms(in: document).prefix(16) {
            switch target {
            case .room(.id(let linked), _):
                switch try RoomSummaryRead.storedDisplayName(of: linked, in: snapshot) {
                case .named(let name)?: rooms[target] = UserText("#" + name.revealForDisplay())
                case .alias(let alias)?: rooms[target] = UserText(alias.rawValue)
                default: rooms[target] = UserText(linked.rawValue)
                }
            case .room(.alias(let alias), _):
                rooms[target] = UserText(alias.rawValue)
            default: break
            }
        }
        // Slack's Activity draws a person as an "@Name" pill and a room as a "#room" one; the row is told where they are.
        let names = ActivityPills.Names(people: people, names: mentioned, rooms: rooms, own: user)
        let preview = builder.preview(of: message) {
            PlainProjection.activityText(of: document, vocabulary: builder.vocabulary, names: names, near: names.ownMention)
        }
        return ActivityPills.split(preview, names: names)
    }
}

/// Local to a single search over one snapshot. Member names can differ between rooms.
private final class ActivitySearchLabels {
    /// Avoid reading the same discussion for each matched reply in this snapshot.
    var subjects: [EventNid: UserText] = [:]
    var roomIDs: [RoomNid: RoomId] = [:]
    /// Names of rooms whose current membership allows describing them.
    var rooms: [RoomNid: RoomDisplayName] = [:]
    /// Room-local sender names and their Matrix identifiers.
    var actors: [RoomNid: [UserNid: (UserId, SenderLabel)]] = [:]
}

/// One group of occurrences with matching text. Keeps no copies of source plaintext beyond a pending read.
private struct ActivitySearchGroup {
    /// The canonical group identity shared with the unsearched feed.
    let id: String
    /// The newest member that matched, which defines this group's position.
    let cursor: ActivityCursor
    /// Matching members in newest-first order.
    var members: [ActivityMember]
}
