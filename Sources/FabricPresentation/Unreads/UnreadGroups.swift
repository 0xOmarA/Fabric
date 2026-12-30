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
    /// Conversations in one additional page.
    nonisolated package static let groupLimit = 50
    /// The messages one group lists at most; the group's header says how many are unread in all.
    package static let messagesPerGroup = 50

    private let query: LiveQuery<UnreadGroupsDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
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
        // Begin while the window is putting the list in place. Waiting
        // for its first frame would leave an empty column for a full turn.
        query.start(readImmediately: true) { [weak self] application in
            self?.applied(application)
        }
    }

    package var content: UnreadGroupsContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The conversations whose groups are collapsed.
    package var collapsed: Set<RoomId> {
        registrar.access(self, keyPath: \.collapsed)
        return storedCollapsed
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        query.runningTasks
    }

    /// Keep the existing page visible while the next one is read. Several
    /// bounds changes at the end of one scroll only request it once.
    package func loadMore() {
        guard case .loaded(let output) = storedContent, let next = output.nextLimit,
              next > query.parameters.groups else { return }
        var request = query.parameters
        request.groups = next
        query.update(request)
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
        let next = storedContent.applying(application)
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
    private let pushRules = StoredPushRules()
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
        var groups: [UnreadGroupRead] = []
        let rooms = try snapshot.query(unreadMainRooms, Int64(parameters.groups) + 1)
        for listed in rooms.prefix(parameters.groups) {
            let nid = listed.nid
            let events = try UnreadStart.unreadEvents(
                room: nid, roomId: listed.room, account: own.user, limit: parameters.messages, decoder: pushRules, in: snapshot)
            guard !events.isEmpty else {
                continue
            }
            let reader = SourceEventReader(room: listed.room, own: own, clear: try ClearArrival.room(nid, in: snapshot))
            let messages = try events.map { event throws(StoreFailure) in
                UnreadMessageRead(event: event, source: try reader.referenced(event, in: snapshot))
            }
            let conversation = try reader.names.conversation(in: snapshot)
            groups.append(UnreadGroupRead(
                room: listed.room, roomName: conversation.name, roomMark: conversation.mark,
                count: listed.count, messages: messages, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot)))
        }
        return UnreadGroupsPage(groups: groups, hasMore: rooms.count > parameters.groups)
    }

    /// The groups, each message classified as its conversation shows it; a group whose messages all left keeps none.
    package func build(_ page: UnreadGroupsPage, parameters: UnreadGroupsParameters, prior: UnreadGroupsOutput?) -> UnreadGroupsOutput {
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
        return UnreadGroupsOutput(groups: groups, nextLimit: page.hasMore ? parameters.groups + UnreadGroupsModel.groupLimit : nil)
    }
}

/// This view shows main-timeline messages. A room whose only unread is a
/// thread mention or a manual flag must not take up a slot in the page.
nonisolated private let unreadMainRooms: some StoreQuery<Int64, WaitingRoom> = SyncModule.query(
    """
    SELECT e.room_nid, r.room_id, u.unread, u.certainty
    FROM room_list_entry AS e
    JOIN room_meta AS m ON m.room_nid = e.room_nid AND m.own_membership = 1
    JOIN room_unread AS u ON u.room_nid = e.room_nid AND u.thread = 2 AND u.root_nid = -1
    JOIN room_ref AS r ON r.room_nid = e.room_nid
    WHERE u.unread > 0
    ORDER BY e.sidebar_order
    LIMIT ?1
    """
)

private nonisolated struct WaitingRoom: SQLRowDecodable, Sendable {
    let nid: RoomNid
    let room: RoomId
    let count: BadgeCount

    init(row: borrowing RowCursor) throws(StoreFailure) {
        let number = try row.int64(0)
        let id = try row.text(1)
        do { nid = try RoomNid(number) } catch { throw row.failure(0, .outOfRange) }
        do { room = try RoomId(id) } catch { throw row.failure(1, .outOfRange) }
        let unread = Int(clamping: try row.int64(2))
        count = try row.int64(3) == 0 ? .exact(unread) : .atLeast(unread)
    }
}

/// What the Unreads view reads.
nonisolated package struct UnreadGroupsParameters: Sendable, Equatable {
    package let account: AccountKey
    /// The conversations read at most.
    package var groups: Int
    /// The messages of one conversation read at most.
    package let messages: Int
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
    let hasMore: Bool
}

/// One conversation with what the snapshot holds of its unread messages.
nonisolated package struct UnreadGroupRead: Sendable {
    /// The conversation.
    package let room: RoomId
    /// Its name, once summarised.
    package let roomName: RoomDisplayName?
    /// Its mark, as its Home row draws it.
    package let roomMark: ConversationMark
    /// Its unread messages in all (the sidebar's number).
    package let count: BadgeCount
    /// The messages listed, oldest first.
    package let messages: [UnreadMessageRead]
    /// Whether the conversation is the server-notices room.
    package let serverNotices: ServerNoticeRoom
}

/// One unread message as the snapshot holds it.
nonisolated package struct UnreadMessageRead: Sendable {
    package let event: EventId
    package let source: ReferencedSource
}

/// One conversation's group in the Unreads view.
nonisolated package struct UnreadGroup: Sendable, Identifiable, Equatable {
    /// The conversation.
    package let id: RoomId
    /// Its name, once summarised.
    package let roomName: RoomDisplayName?
    /// Its mark, as its Home row draws it.
    package let roomMark: ConversationMark
    /// Its unread messages in all, which may be more than the rows listed.
    package let count: BadgeCount
    /// The rows, oldest first.
    package let messages: [UnreadMessageRow]
}

/// One unread message's row.
nonisolated package struct UnreadMessageRow: Sendable, Identifiable, Equatable {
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
    package let nextLimit: Int?
}

/// What the Unreads view shows.
package typealias UnreadGroupsContent = QueryContent<UnreadGroupsOutput>
