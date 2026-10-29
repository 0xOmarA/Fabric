package import FabricCore
package import FabricStore
internal import FabricSync
internal import os

/// Go > Jump to First Unread (ES 1.8.8): the first event of the main timeline after the read-marker line, so the jump
/// lands exactly where the timeline draws the line (`ReadMarkerLine`: the room's `m.fully_read`, else the read
/// position), found by walking back from the live end page by page, at most `firstUnreadReach` rows, then settling for
/// the oldest event reached.
///
/// ```swift
/// if case .event(let event) = await FirstUnreadSearch(user: me, readers: readers).firstUnread(in: room) { timeline.focus(on: event) }
/// ```
nonisolated package struct FirstUnreadSearch: Sendable {
    /// The most rows Jump to First Unread walks back before it settles for the oldest it reached.
    package static let firstUnreadReach = 10_000

    /// The account's own user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool

    /// The search of `user`'s account through `readers`.
    package init(user: UserId, readers: ReaderPool) {
        self.user = user
        self.readers = readers
    }

    /// Go › Jump to First Unread: the first event of the main timeline after the read-marker line (the room's
    /// `m.fully_read`, else the read position, `ReadMarkerLine`), so the jump lands where the line is, walking back from
    /// the live end page by page (at most `firstUnreadReach` rows, then the oldest reached).
    package func firstUnread(in room: RoomId) async -> FirstUnread {
        let position: ReadMarkerLinePosition
        do {
            position = try await readers.read { snapshot throws(StoreFailure) -> ReadMarkerLinePosition in
                guard case .interned(let nid) = try snapshot.lookup(room) else {
                    return .beforeEverything
                }
                return try ReadMarkerLine.position(room: nid, account: user, in: snapshot)
            }.value
        } catch {
            Log.ui.error("the read position could not be read: \(String(describing: error), privacy: .public)")
            return .none
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: readers, area: .timeline, migrations: .empty))
        var walked: [TimelineRow] = []
        var request: WindowRequest
        do {
            request = .latest(try WindowRows(TimelineWindow.maximumRows))
        } catch {
            return .none
        }
        while walked.count < Self.firstUnreadReach {
            let page: [TimelineRow]
            do {
                guard case .window(let window) = try await windows.window(room: room, request).value else {
                    break
                }
                page = window.items
            } catch {
                Log.ui.error("the timeline could not be read for its first unread event: \(String(describing: error), privacy: .public)")
                return .none
            }
            walked = page + walked
            guard let oldest = page.first, Self.reachesBack(page, to: position) == .stillAfter else {
                break
            }
            do {
                request = .before(oldest.cursor, try WindowRows(TimelineWindow.maximumRows))
            } catch {
                break
            }
        }
        return Self.firstEvent(of: walked, after: position)
    }

    /// Whether `page`, the oldest rows walked so far, reaches back to `position`.
    private static func reachesBack(_ page: [TimelineRow], to position: ReadMarkerLinePosition) -> WalkReach {
        guard case .after(let line, _) = position, let oldest = page.first else {
            return .stillAfter
        }
        return oldest.cursor.order <= line ? .reached : .stillAfter
    }

    /// The first event row of `rows` after `position`, or the oldest event when all of them are after it.
    private static func firstEvent(of rows: [TimelineRow], after position: ReadMarkerLinePosition) -> FirstUnread {
        let unread = rows.filter { row in
            guard case .event = row.content else {
                return false
            }
            guard case .after(let line, _) = position else {
                return true
            }
            return row.cursor.order > line
        }
        guard let first = unread.first, case .event(let event) = first.content else {
            return .none
        }
        return .event(event.id)
    }
}

/// Where Jump to First Unread goes.
nonisolated package enum FirstUnread: Sendable, Equatable {
    /// This event.
    case event(EventId)
    /// Nothing is unread, or the timeline cannot be read.
    case none
}

/// Whether a walk back reached the read position.
nonisolated private enum WalkReach: Equatable {
    /// The oldest row walked is at or before it.
    case reached
    /// Every row walked is after it.
    case stillAfter
}
