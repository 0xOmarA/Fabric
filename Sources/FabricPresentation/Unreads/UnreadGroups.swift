package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import Observation

/// The Unreads view's groups (Slack's All unreads, shortcut census rows 042 to 046): every conversation with unread
/// messages, in the sidebar's order, each with its unread messages oldest first, read in one snapshot. Each group
/// lists exactly what the New line and the sidebar's number say is unread (`UnreadStart.unreadEvents`), so a
/// conversation marked unread from a message lists from that message.
///
/// The model keeps which groups the person collapsed, per conversation, while the view lives; a group that leaves the
/// view (read here or elsewhere) forgets it.
///
/// ```swift
/// let unreads = UnreadGroupsModel(own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter)
/// unreads.setCollapsed(true, room)   // ← on a group
/// ```
package final class UnreadGroupsModel: Observable {
    /// The conversations one read takes at most.
    package static let groupLimit = 50
    /// The messages one group lists at most; the group's header says how many are unread in all.
    package static let messagesPerGroup = 50

    /// The live query.
    private let query: LiveQuery<UnreadGroupsDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The groups shown.
    private var storedContent: UnreadGroupsContent = .loading
    /// The conversations whose groups the person collapsed.
    private var storedCollapsed: Set<RoomId> = []

    /// The unread messages of `own`'s account.
    package init(own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter) {
        query = LiveQuery(
            definition: UnreadGroupsDefinition(own: own),
            parameters: UnreadGroupsParameters(
                account: own.account, groups: Self.groupLimit, messages: Self.messagesPerGroup, formatter: formatter),
            reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The groups shown.
    package var content: UnreadGroupsContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The conversations whose groups are collapsed.
    package var collapsed: Set<RoomId> {
        registrar.access(self, keyPath: \.collapsed)
        return storedCollapsed
    }

    /// The store version the groups were read at (tests wait for the read a commit asked for).
    package var shownVersion: ShownVersion {
        query.shownVersion
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        query.runningTasks
    }

    /// Collapses or opens `room`'s group (← and →).
    package func setCollapsed(_ collapsed: Bool, _ room: RoomId) {
        registrar.withMutation(of: self, keyPath: \.collapsed) {
            if collapsed {
                storedCollapsed.insert(room)
            } else {
                storedCollapsed.remove(room)
            }
        }
    }

    /// Reads the store again after a failed read.
    package func retry() {
        switch storedContent {
        case .failed, .failedKeeping: query.refresh()
        case .loading, .loaded: break
        }
    }

    /// Takes one application, forgetting the collapse of groups that left.
    private func applied(_ application: QueryApplication<UnreadGroupsOutput>) {
        let next: UnreadGroupsContent =
            switch (application, storedContent) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
        if case .output(let output, _) = application {
            let shown = Set(output.groups.map(\.id))
            if !storedCollapsed.isSubset(of: shown) {
                registrar.withMutation(of: self, keyPath: \.collapsed) {
                    storedCollapsed.formIntersection(shown)
                }
            }
        }
    }
}

/// The Unreads view's live query: the conversations with unread messages, then each one's messages.
nonisolated package struct UnreadGroupsDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship, the device the authenticity of decrypted messages.
    package let own: OwnDevice

    /// A definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The counts and the read position, what a row shows of its message (decryption, edits, names) and the list's order.
    package var interest: Set<InputKind> {
        [.unreadCounts, .receipts, .accountData, .timeline, .decryption, .relations, .redactions, .summary, .trust, .membership, .roomListOrder, .roomState]
    }

    /// Any change of those inputs, wherever it is marked: the groups span every conversation.
    package func touches(_ changes: DirtySet, parameters: UnreadGroupsParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The conversations in the sidebar's order with their unread messages, each read as a quote reads it.
    package func read(_ parameters: UnreadGroupsParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadGroupsPage {
        let facts = RoomFacts(account: own.user)
        var groups: [UnreadGroupRead] = []
        for listed in try snapshot.query(RoomListPageQuery.unread, Int64(parameters.groups)) {
            guard case .counted(let totals) = listed.unread, totals.unread > 0, case .member = listed.standing,
                case .interned(let nid) = try snapshot.lookup(listed.room)
            else {
                continue
            }
            let events = try UnreadStart.unreadEvents(
                room: nid, roomId: listed.room, account: own.user, limit: parameters.messages, in: snapshot)
            guard !events.isEmpty else {
                continue
            }
            var names = SenderNames()
            var messages: [UnreadMessageRead] = []
            let clear = try ClearArrival.room(listed.room, in: snapshot)
            for event in events {
                let read = try SourceEventReader(room: listed.room, own: own, clear: clear, names: names).referenced(event, in: snapshot)
                names = read.names
                messages.append(UnreadMessageRead(event: event, source: read.source))
            }
            let conversation = try Self.conversation(listed.room, facts: facts, in: snapshot)
            groups.append(UnreadGroupRead(
                room: listed.room, roomName: conversation.0, roomMark: conversation.1, count: Int(clamping: totals.unread),
                messages: messages, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot)))
        }
        return UnreadGroupsPage(groups: groups)
    }

    /// Reads the same directness and join-rule glyph as the Home list.
    private static func conversation(_ room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (RoomDisplayName?, MentionConversationMark)
    {
        let access = RoomAccessGlyph(joinRule: try facts.joinRule(of: room, in: snapshot))
        switch try RoomSummaryRead.summary(of: room, in: snapshot) {
        case .summarised(let summary):
            return (summary.displayName, summary.directness == .direct ? .person : .room(access))
        case .notSummarised:
            return (nil, .room(access))
        }
    }

    /// The groups, each message classified as its conversation shows it; a group whose messages all left keeps none.
    package func build(_ page: UnreadGroupsPage, parameters: UnreadGroupsParameters, prior: Prior<UnreadGroupsOutput>) -> UnreadGroupsOutput {
        let groups = page.groups.compactMap { group -> UnreadGroup? in
            let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: group.serverNotices, formatter: parameters.formatter)
            let rows = group.messages.compactMap { message -> UnreadMessageRow? in
                let event = classifier.referenced(message.source)
                guard case .shown(let shown) = event else {
                    return nil
                }
                return UnreadMessageRow(
                    id: message.event, room: group.room, time: TimelineBuilder.header(of: shown)?.time ?? "", event: event,
                    destination: .event(parameters.account, group.room, message.event, .main))
            }
            guard !rows.isEmpty else {
                return nil
            }
            return UnreadGroup(id: group.room, roomName: group.roomName, roomMark: group.roomMark, count: group.count, messages: rows)
        }
        return UnreadGroupsOutput(groups: groups)
    }
}

/// What the Unreads view reads.
nonisolated package struct UnreadGroupsParameters: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The conversations read at most.
    package let groups: Int
    /// The messages of one conversation read at most.
    package let messages: Int
    /// The formatter of times.
    package let formatter: TimeFormatter

    /// Parameters from their parts.
    package init(account: AccountKey, groups: Int, messages: Int, formatter: TimeFormatter) {
        self.account = account
        self.groups = groups
        self.messages = messages
        self.formatter = formatter
    }
}

/// One snapshot's groups.
nonisolated package struct UnreadGroupsPage: Sendable {
    /// The groups in the sidebar's order.
    package let groups: [UnreadGroupRead]
}

/// One conversation with what the snapshot holds of its unread messages.
nonisolated package struct UnreadGroupRead: Sendable {
    /// The conversation.
    package let room: RoomId
    /// Its name, once summarised.
    package let roomName: RoomDisplayName?
    /// Its mark, as its Home row draws it.
    package let roomMark: MentionConversationMark
    /// Its unread messages in all (the sidebar's number).
    package let count: Int
    /// The messages listed, oldest first.
    package let messages: [UnreadMessageRead]
    /// Whether the conversation is the server-notices room.
    package let serverNotices: ServerNoticeRoom
}

/// One unread message as the snapshot holds it.
nonisolated package struct UnreadMessageRead: Sendable {
    /// The message.
    package let event: EventId
    /// Its source.
    package let source: ReferencedSource
}

/// One conversation's group in the Unreads view.
nonisolated package struct UnreadGroup: Sendable, Identifiable, Equatable {
    /// The conversation.
    package let id: RoomId
    /// Its name, once summarised.
    package let roomName: RoomDisplayName?
    /// Its mark, as its Home row draws it.
    package let roomMark: MentionConversationMark
    /// Its unread messages in all, which may be more than the rows listed.
    package let count: Int
    /// The rows, oldest first.
    package let messages: [UnreadMessageRow]
}

/// One unread message's row.
nonisolated package struct UnreadMessageRow: Sendable, Identifiable, Equatable {
    /// The message.
    package let id: EventId
    /// Its conversation.
    package let room: RoomId
    /// Its time, formatted.
    package let time: String
    /// The message as a quote shows it: its sender and text.
    package let event: ReferencedEvent
    /// Where opening the row goes: the message, in its conversation.
    package let destination: Destination
}

/// What the builder produces.
nonisolated package struct UnreadGroupsOutput: Sendable, Equatable {
    /// The groups in the sidebar's order.
    package let groups: [UnreadGroup]
}

/// What the Unreads view shows.
package enum UnreadGroupsContent {
    /// The first read has not finished.
    case loading
    /// The groups.
    case loaded(UnreadGroupsOutput)
    /// The last read failed; the groups before stay shown.
    case failedKeeping(UnreadGroupsOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}
