package import FabricCore
import Foundation
internal import Synchronization

// MARK: Conversations and people (the directories; R12)

/// Conversation and people suggestions for the current account.
nonisolated package protocol SearchPanelDirectory: Sendable {
    /// The joined and invited conversations matching `text`, with their addresses, the directory's best first.
    func conversations(matching text: String) async -> [SearchPanelConversation]
    /// The people matching `text`, the directory's best first.
    func people(matching text: String) async -> [SearchPerson]
    /// The conversations of `rooms`, in that order (the recents).
    func conversations(of rooms: [RoomId]) async -> [SearchConversation]
}

/// Whole-name prefixes precede later matching words, with localized sorting within each group.
nonisolated package enum SearchNameOrder {
    /// The directory's rank can flip on the last letter. Keep identical
    /// names in address order while the person chooses between them.
    package static func ordered(_ rooms: [SearchPanelConversation], query: String) -> [SearchPanelConversation] {
        ordered(rooms, query: query, name: \.conversation.name) { $0.conversation.address ?? $0.conversation.room.rawValue }
    }

    package static func ordered(_ people: [SearchPerson], query: String) -> [SearchPerson] {
        if query.hasPrefix("@") {
            return ordered(people, query: query, name: { SearchConversation.localPart(of: $0.user.rawValue) }, address: \.user.rawValue)
        }
        return ordered(people, query: query, name: \.name, address: \.user.rawValue)
    }

    package static func ordered<Item>(_ items: [Item], query: String, name: (Item) -> String, address: (Item) -> String = { _ in "" }) -> [Item] {
        let typed = SearchPanelRules.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let keyed = items.map { item in
            let title = name(item)
            return (item: item, tier: tier(of: title, query: typed), name: title)
        }
        return keyed.sorted { left, right in
            if left.tier != right.tier {
                return left.tier < right.tier
            }
            let byName = left.name.localizedStandardCompare(right.name)
            if byName != .orderedSame {
                return byName == .orderedAscending
            }
            return address(left.item) < address(right.item)
        }.map(\.item)
    }

    /// 0 when the name begins with the query, 1 when a later word does, 2 otherwise.
    static func tier(of name: String, query: String) -> Int {
        let folded = SearchPanelRules.fold(name).trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        guard !query.isEmpty else {
            return 0
        }
        let typed = query.trimmingCharacters(in: CharacterSet(charactersIn: "#@"))
        if folded.hasPrefix(typed) {
            return 0
        }
        let words = folded.split { !$0.isLetter && !$0.isNumber }
        return words.dropFirst().contains { $0.hasPrefix(typed) } ? 1 : 2
    }
}

// MARK: Recent searches (O6, V4)

/// The account's recent searches: up to ten, newest first, sealed in the store as message text is. The store step that
/// keeps them is the lead's to give; `InMemoryRecentSearches` stands in until then.
nonisolated package protocol RecentSearchKeeping: Sendable {
    /// An immediately available snapshot for the first frame. Never read storage on the caller's thread.
    var cachedRecents: [String]? { get }
    /// The recent searches, newest first, up to the panel's limit.
    func recent() async -> [String]
    /// `query` was run: it becomes the newest (moved up if kept), the oldest beyond five goes.
    func remember(_ query: String) async
    /// `query` is removed.
    func forget(_ query: String) async
    /// Every recent search is removed (Clear, turning the setting off, signing out).
    func forgetAll() async
}

extension RecentSearchKeeping {
    /// Storage-backed sources without an in-memory view answer asynchronously.
    package var cachedRecents: [String]? { nil }
}

/// Recent searches held in memory only: what the store step will keep, without keeping it past the process. A lock,
/// not an actor, holds them, so signing out empties them at once (`forgetAllNow()`), before anything else can read them.
nonisolated package final class InMemoryRecentSearches: RecentSearchKeeping {
    /// The searches, newest first.
    private let kept: Mutex<[String]>

    /// The newest searches, up to the panel's limit.
    package init(_ kept: [String] = []) {
        self.kept = Mutex(Array(kept.prefix(SearchPanelRules.recentSearchLimit)))
    }

    /// The same bounded, account-local list before the first layout.
    package var cachedRecents: [String]? { kept.withLock { $0 } }

    /// Newest first.
    package func recent() async -> [String] {
        kept.withLock { $0 }
    }

    /// Keeps `query` first; an empty query is not kept.
    package func remember(_ query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        kept.withLock { kept in
            kept.removeAll { $0 == trimmed }
            kept.insert(trimmed, at: 0)
            kept = Array(kept.prefix(SearchPanelRules.recentSearchLimit))
        }
    }

    /// Removes `query`.
    package func forget(_ query: String) async {
        kept.withLock { $0.removeAll { $0 == query } }
    }

    /// Removes all.
    package func forgetAll() async {
        forgetAllNow()
    }

    /// Removes all at once (the account signed out).
    package func forgetAllNow() {
        kept.withLock { $0 = [] }
    }
}
