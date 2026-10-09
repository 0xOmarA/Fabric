package import FabricCore
internal import FabricPresentation
package import FabricSearch
package import FabricStore
internal import FabricSync
package import FabricUI
package import Foundation
internal import os

/// The quick switcher's rooms (ES 1.8.7, ⌘K; DC 14.6, SEARCH-06): the room directory of DC's search, which matches
/// room names, aliases, topics and the members of small rooms offline, so an unnamed direct chat is found by its
/// member. The empty query offers the rooms the list shows, in its order.
///
/// Titles come from the room summaries of the same snapshot, formatted as the room list formats them.
///
/// ```swift
/// let switcher = QuickSwitcherController(source: QuickSwitchRooms(readers: readers, listed: list.displayed, locale: locale))
/// ```
nonisolated package struct QuickSwitchRooms: QuickSwitcherSource {
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The rooms the list showed when the switcher opened, in list order.
    private let listed: [RoomId]
    /// The locale titles are formatted in.
    private let locale: Locale

    /// The rooms of the account read through `readers`; `listed` is offered for the empty query.
    package init(readers: ReaderPool, listed: [RoomId], locale: Locale) {
        self.readers = readers
        self.listed = listed
        self.locale = locale
    }

    /// At most `limit` rooms matching `query`, best first.
    @concurrent package func rooms(matching query: String, limit: Int) async -> [QuickSwitcherItem] {
        let rooms: [RoomId]
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            rooms = Array(listed.prefix(limit))
        } else {
            do {
                rooms = try await DirectorySearch(readers: readers, damage: LoggedSearchDamage()).rooms(matching: UserText(query), limit: limit)
            } catch {
                Log.ui.error("the quick switcher could not search: \(String(describing: error), privacy: .public)")
                return []
            }
        }
        let names: [RoomTitledName]
        do {
            names = try await readers.read { snapshot throws(StoreFailure) -> [RoomTitledName] in
                var found: [RoomTitledName] = []
                for room in rooms {
                    if case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) {
                        found.append(RoomTitledName(room: room, name: summary.displayName))
                    }
                }
                return found
            }.value
        } catch {
            Log.ui.error("the quick switcher could not read room names: \(String(describing: error), privacy: .public)")
            return []
        }
        let locale = locale
        return await MainActor.run {
            names.map { QuickSwitcherItem(room: $0.room, title: RoomListText.title(RoomTitle($0.name, locale: locale), locale: locale)) }
        }
    }
}

/// A room with its display name.
nonisolated private struct RoomTitledName: Sendable {
    /// The room.
    let room: RoomId
    /// Its display name.
    let name: RoomDisplayName
}

/// Damage of the search tables found by a window's query: logged; the owner's search verification job finds the same
/// damage and rebuilds the tables (DC 14.5, D15), which a reader cannot do.
nonisolated package struct LoggedSearchDamage: SearchDamageSink {
    /// A sink.
    package init() {}

    /// Logs the damaged target.
    package func damaged(_ target: SearchRebuildTarget) async {
        Log.ui.fault("a search query found damaged search tables: \(String(describing: target), privacy: .public)")
    }
}
