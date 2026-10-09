package import FabricCore

/// The rooms the main window showed, for Go › Back and Go › Forward (ES 1.8.8, ⌘[ and ⌘]).
///
/// Every room the window shows is visited; visiting the room already current changes nothing, so Back and Forward,
/// which show the room they move to, never add an entry of their own. Visiting a room after going back drops the
/// rooms ahead, as a browser does. The history keeps the newest `limit` entries, so a long session holds at most
/// that many.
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

    /// An empty history.
    package init() {}

    /// The entry the window shows, if any.
    package var current: HistoryEntry? {
        guard case .at(let index) = position, entries.indices.contains(index) else {
            return nil
        }
        return entries[index]
    }

    /// Records that the window shows `entry`.
    package mutating func visit(_ entry: HistoryEntry) {
        guard current != entry else {
            return
        }
        if case .at(let index) = position {
            entries.removeSubrange((index + 1)...)
        }
        entries.append(entry)
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
        position = .at(entries.count - 1)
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

/// One room the window showed.
nonisolated package struct HistoryEntry: Sendable, Hashable {
    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId

    /// An entry of `room` of `account`.
    package init(account: AccountKey, room: RoomId) {
        self.account = account
        self.room = room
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
