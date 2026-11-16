package import FabricCore
package import Foundation

/// How much this person uses each conversation and person, for the order of R12 ("then by use"). Nothing stores it
/// yet: the new search store will keep the last ten openings of each item (Slack's frecency, Slack §3.3). Until then
/// `NoSearchUse` answers that nothing was opened, and the lists fall through to alphabetical order.
///
/// ```swift
/// let resolver = DirectoryValueResolver(readers: readers, account: me, use: NoSearchUse())
/// ```
package protocol SearchUseHistory: Sendable {
    /// The last openings of each of `rooms`, newest first, at most ten each; a room never opened is left out.
    func openings(ofConversations rooms: [RoomId]) async -> [RoomId: [Date]]
    /// The last openings of a conversation with each of `people` (their direct conversation or their profile),
    /// newest first, at most ten each; a person never opened is left out.
    func openings(ofPeople people: [UserId]) async -> [UserId: [Date]]
    /// The conversations opened most, best first by `SearchFrecency` at `now`, at most `limit`: what an empty In
    /// popover offers first.
    func mostUsedConversations(limit: Int, now: Date) async -> [RoomId]
    /// The people opened most, best first by `SearchFrecency` at `now`, at most `limit`: what an empty From popover
    /// offers first.
    func mostUsedPeople(limit: Int, now: Date) async -> [UserId]
}

/// The stand-in until the search store keeps openings: nothing was ever opened.
package struct NoSearchUse: SearchUseHistory {
    /// The stand-in.
    package init() {}

    /// Nothing.
    package func openings(ofConversations rooms: [RoomId]) async -> [RoomId: [Date]] { [:] }
    /// Nothing.
    package func openings(ofPeople people: [UserId]) async -> [UserId: [Date]] { [:] }
    /// Nothing.
    package func mostUsedConversations(limit: Int, now: Date) async -> [RoomId] { [] }
    /// Nothing.
    package func mostUsedPeople(limit: Int, now: Date) async -> [UserId] { [] }
}

/// Slack's frecency (spec R12, Slack §3.3): the last ten openings of an item, each weighted by its age at `now`: 100
/// within 4 hours, 80 within a day, 60 within 3 days, 40 within a week, 20 within a month (30 days), 10 within 90 days,
/// 0 older. The sum orders items by use.
package enum SearchFrecency {
    /// The openings counted.
    package static let openingsCounted = 10

    /// The score of `openings` (any order) at `now`; an opening in the future counts as now.
    package static func score(of openings: [Date], now: Date) -> Int {
        openings.sorted(by: >).prefix(openingsCounted).reduce(0) { total, opening in
            total + weight(age: max(0, now.timeIntervalSince(opening)))
        }
    }

    /// The weight of an opening `age` seconds old.
    static func weight(age: TimeInterval) -> Int {
        let hour: TimeInterval = 3_600
        let day = 24 * hour
        switch age {
        case ..<(4 * hour): return 100
        case ..<day: return 80
        case ..<(3 * day): return 60
        case ..<(7 * day): return 40
        case ..<(30 * day): return 20
        case ..<(90 * day): return 10
        default: return 0
        }
    }
}
