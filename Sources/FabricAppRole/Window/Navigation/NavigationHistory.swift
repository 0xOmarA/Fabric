package import AppKit
package import FabricCore
package import FabricUI
package import FabricPresentation

/// The places the main window showed, for Go › Back and Go › Forward (ES 1.8.8, ⌘[ and ⌘]).
///
/// Every conversation the window shows is visited, and so is every message it lands on (a link, a search result, a
/// notification), also inside the conversation already shown, and every header tab the person chooses in it; visiting what is current changes nothing, so Back and
/// Forward, which show the entry they move to, never add an entry of their own. Before the window moves on, the entry it
/// leaves keeps where the person was reading (`keepPlace(_:)`), so Back returns to that row at the same offset. Visiting
/// after going back drops the entries ahead, as a browser does. The history keeps the newest `limit` entries, so a long
/// session holds at most that many.
///
/// ```swift
/// history.visit(HistoryEntry(account: key, room: room))
/// if case .moved(let entry) = history.step(.back) { show(entry) }
/// ```
nonisolated package struct NavigationHistory: Sendable, Equatable {
    /// The most entries kept.
    package static let limit = 100

    /// The entries, oldest first.
    package private(set) var entries: [HistoryEntry] = []
    /// Where the window stands among them.
    package private(set) var position = HistoryPosition.empty
    /// The conversations the window showed, the one shown last first, each once, a step through the history included
    /// (Slack's History card).
    package private(set) var recent: [RoomId] = []

    /// An empty history.
    package init() {}

    /// The entry the window shows, if any.
    package var current: HistoryEntry? {
        guard case .at(let index) = position, entries.indices.contains(index) else {
            return nil
        }
        return entries[index]
    }

    /// The feed and its successive details share one stop. The visit it
    /// interrupted still knows the room, sidebar, open thread and editor.
    var coveredByActivity: HistoryEntry? {
        guard current?.activity != nil, let index = target(of: .back) else { return nil }
        let covered = entries[index]
        return covered.isRoomVisit && covered.activity == nil ? covered : nil
    }

    /// Use the last visit, even if an earlier one had a thread open.
    /// A closed thread must stay closed.
    func interruptedThread(in room: RoomId, returningTo sidebar: RoomListFilter) -> HistoryEntry? {
        guard case .at(let index) = position, current?.room != room,
              var visit = entries.prefix(index).last(where: { $0.room == room && $0.isRoomVisit && $0.activity == nil }),
              visit.target.tab == .messages, visit.threadPlace != nil else { return nil }
        // The outgoing message can remain visible as the next sidebar arrives.
        // A row offset from Home means nothing in the list of DMs.
        if visit.sidebar != sidebar {
            visit.sidebar = sidebar
            visit.sidebarOffset = nil
        }
        return visit
    }

    /// Records that the window shows `entry`.
    package mutating func visit(_ entry: HistoryEntry) {
        guard current?.shows(entry) != true else {
            return
        }
        if case .at(let index) = position {
            entries.removeSubrange((index + 1)...)
            // The inbox and the source open beside it are one workspace. Stepping
            // through notifications updates that stop instead of burying the room
            // where the person was working under a stack of intermediate rows.
            if entry.activity != nil, entries[index].activity != nil, entries[index].account == entry.account {
                entries.removeLast()
            }
        }
        entries.append(entry)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        position = .at(entries.count - 1)
        if entry.isRoomVisit { showed(entry.room) }
    }

    /// Puts `room` first among the recent conversations.
    private mutating func showed(_ room: RoomId) {
        recent.removeAll { $0 == room }
        recent.insert(room, at: 0)
        if recent.count > Self.limit {
            recent.removeLast(recent.count - Self.limit)
        }
    }

    /// Keeps `places` as where the person was reading the current entry, in the conversation and in the thread card
    /// beside it, which Back returns to.
    package mutating func keepPlace(_ places: LeftPlaces) {
        guard let main = places.main, case .at(let index) = position, entries.indices.contains(index), entries[index].isRoomVisit,
            entries[index].room == main.timeline.room,
            entries[index].account == main.timeline.account
        else {
            return
        }
        entries[index].place = main
        entries[index].keepsDraftAside = places.keepsDraftAside
        if let sidebar = places.sidebar {
            entries[index].sidebar = sidebar
            entries[index].sidebarOffset = places.sidebarOffset
        }
        if entries[index].target.tab == .files, let files = places.files, files.room == main.timeline.room {
            entries[index].files = files
        }
        entries[index].threadPlace = places.thread.flatMap {
            $0.reading.timeline.account == main.timeline.account && $0.reading.timeline.room == main.timeline.room ? $0 : nil
        }
    }

    /// A page remembers identifiers and offsets only. Its next visit reads the live account again.
    mutating func keepPage(_ page: HistoryPage) {
        guard case .at(let index) = position, current?.page?.link == page.link else { return }
        entries[index].target = .page(page)
    }

    /// Discards visits to a withdrawn request and keeps the most recent place before it when it was current.
    mutating func removeVisits(to room: RoomId) {
        guard case .at(let index) = position else {
            entries.removeAll { $0.room == room }
            recent.removeAll { $0 == room }
            return
        }
        recent.removeAll { $0 == room }
        let discardedCurrent = entries[index].room == room
        let earlier = entries.prefix(index).count { $0.room != room }
        entries.removeAll { $0.room == room }
        let remainingPosition = discardedCurrent ? earlier - 1 : earlier
        position = entries.indices.contains(remainingPosition) ? .at(remainingPosition) : .empty
    }

    /// Whether a step in `direction` exists.
    package func canStep(_ direction: HistoryDirection) -> Bool {
        target(of: direction) != nil
    }

    /// Moves one entry in `direction` and returns it, or says that no entry lies that way.
    package mutating func step(_ direction: HistoryDirection) -> HistoryStep {
        guard let index = target(of: direction) else {
            return .atEnd
        }
        position = .at(index)
        if entries[index].isRoomVisit { showed(entries[index].room) }
        return .moved(entries[index])
    }

    /// The index one step in `direction`, when one exists.
    private func target(of direction: HistoryDirection) -> Int? {
        guard case .at(let index) = position else {
            return nil
        }
        let next =
            switch direction {
            case .back: index - 1
            case .forward: index + 1
            }
        return entries.indices.contains(next) ? next : nil
    }
}

/// One place the window showed: a conversation, or a message in it the window landed on.
nonisolated package struct HistoryEntry: Sendable, Hashable {
    package let account: AccountKey
    /// The room, or the conversation under a sidebar page.
    package let room: RoomId
    /// What the window landed on.
    package fileprivate(set) var target: HistoryTarget
    /// The saved sidebar page for a visit outside the room timeline.
    var page: HistoryPage? {
        if case .page(let page) = target { return page }
        return nil
    }
    /// Where the person was reading when the window moved on, once it did.
    package var place: ReadingPlace?
    /// This visit left an empty reply with the saved message outside the box.
    var keepsDraftAside = false
    /// Where the person was reading the thread card open beside it then, if one was.
    var threadPlace: ThreadVisit?
    /// The filter, selection and scroll offset of this particular visit.
    var files: FilesTabPlace?
    /// Where this conversation was read. The same person can be open in Home or DMs.
    var sidebar: RoomListFilter?
    /// The room's distance from the top of this sidebar when the person left.
    var sidebarOffset: CGFloat?
    /// The Activity list can cover the room, or show a specific source beside it.
    var activity: ActivityPlace?

    var isRoomVisit: Bool { page == nil && activity != .feed }

    package init(account: AccountKey, room: RoomId, target: HistoryTarget = .conversation) {
        self.account = account
        self.room = room
        self.target = target
    }

    /// Whether this entry shows what `other` shows, whatever reading place either keeps.
    package func shows(_ other: HistoryEntry) -> Bool {
        if let page { return account == other.account && page.link == other.page?.link }
        return account == other.account && room == other.room && target == other.target && activity == other.activity
    }
}

/// The live inbox owns its query and rows. Keep only the open group's identifier
/// and its original reply scope, never an old notification or message preview.
nonisolated enum ActivityPlace: Hashable, Sendable {
    case feed
    case source(String, ActivityReplySource?)
}

/// An open thread can stay beside a message the person is writing to the room.
nonisolated struct ThreadVisit: Sendable, Hashable {
    let reading: ReadingPlace
    let replying: Bool

    var replyDraft: TimelineKey? { replying ? reading.timeline : nil }
}

/// Where the person was reading when the window moved on: the conversation, and the thread card beside it if one was open.
nonisolated package struct LeftPlaces: Sendable, Hashable {
    /// The conversation's place.
    package let main: ReadingPlace?
    /// The thread card's place.
    let thread: ThreadVisit?
    let sidebar: RoomListFilter?
    let sidebarOffset: CGFloat?
    let files: FilesTabPlace?
    let keepsDraftAside: Bool

    /// Places of their parts.
    init(
        main: ReadingPlace?, thread: ThreadVisit? = nil, sidebar: RoomListFilter? = nil, sidebarOffset: CGFloat? = nil,
        files: FilesTabPlace? = nil, keepsDraftAside: Bool = false
    ) {
        self.main = main
        self.thread = thread
        self.sidebar = sidebar
        self.sidebarOffset = sidebarOffset
        self.files = files
        self.keepsDraftAside = keepsDraftAside
    }
}

/// Unlike a transient preview, a sidebar destination is a stop on the path between rooms.
nonisolated package enum HistoryPage: Sendable, Hashable {
    /// The directory tab, its search, and the result under inspection.
    case directories(DirectoryPagePlace)
    /// The Threads list and the reply being written there.
    case threads(ThreadsPagePlace)
    /// The Drafts or Sent list and the card being read.
    case drafts(DraftsPagePlace)

    /// The sidebar destination shared by all visits to this page.
    var link: SidebarLink {
        switch self {
        case .directories: .directories
        case .threads: .threads
        case .drafts: .draftsAndSent
        }
    }
}

/// A fresh list can contain new items above the one the reader left, or omit that item.
nonisolated struct PageAnchor<ID: Hashable & Sendable>: Hashable, Sendable {
    /// Stable identity of the row to hold, usually the first visible row.
    let first: ID
    /// Distance from the start of that row to the visible top edge.
    let offset: CGFloat

    /// Keep an active editor at the same height, or keep the first visible line.
    @MainActor init?(table: NSTableView, scroll: NSScrollView, holding: Int? = nil, id: (Int) -> ID?) {
        let visible = scroll.contentView.bounds
        let row = holding ?? table.rows(in: visible).location
        guard row != NSNotFound, let first = id(row) else { return nil }
        self.first = first
        offset = visible.minY - table.rect(ofRow: row).minY
    }

    /// Resolves the row in the current list before reapplying the saved offset.
    @MainActor func restore(table: NSTableView, scroll: NSScrollView, index: (ID) -> Int?) {
        guard let row = index(first), row < table.numberOfRows else { return }
        let clip = scroll.contentView
        var viewport = clip.bounds
        viewport.origin.y = table.rect(ofRow: row).minY + offset
        let origin = clip.constrainBoundsRect(viewport).origin
        guard abs(origin.y - clip.bounds.minY) > 0.25 else { return }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}

/// What a history entry landed on.
nonisolated package enum HistoryTarget: Sendable, Hashable {
    /// A sidebar page reached while a room was open.
    case page(HistoryPage)
    /// The conversation, at its newest messages or where the person was reading.
    case conversation
    /// A message of it (a link, a search result, a notification), which Forward lands on again with its flash.
    case message(EventId)
    /// One of its header's tabs other than Messages (Threads, Pins, Files), chosen by the person.
    case tab(HeaderTab)

    /// The target of choosing `tab`: the conversation for Messages, else the tab.
    package init(tab: HeaderTab) {
        self = tab == .messages ? .conversation : .tab(tab)
    }

    /// The header tab this target shows: its tab, else Messages.
    package var tab: HeaderTab {
        if case .tab(let tab) = self {
            return tab
        }
        return .messages
    }
}

/// Where the window stands in its history.
nonisolated package enum HistoryPosition: Sendable, Equatable {
    /// No room was shown yet.
    case empty
    /// At this entry.
    case at(Int)
}

/// A direction of Go › Back and Go › Forward.
nonisolated package enum HistoryDirection: Sendable, Equatable {
    /// Back, ⌘[.
    case back
    /// Forward, ⌘].
    case forward
}

/// What a step found.
nonisolated package enum HistoryStep: Sendable, Equatable {
    /// The window moves to this entry.
    case moved(HistoryEntry)
    /// No entry lies that way.
    case atEnd
}
