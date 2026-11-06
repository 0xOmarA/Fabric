import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestServer
import Foundation

/// The readings the rig's catch-up tests assert on, as named functions instead of closures written in a test's body.
///
/// A closure written inside a `HostRig.with` body is compiled in that async, isolated closure's context, and Swift 6.4
/// mis-compiles some of them there: a predicate passed to a typed-throws standard-library method (`filter`,
/// `allSatisfy`, `first(where:)`) is emitted as throwing `any Error` and called as throwing `Never`, which the SIL
/// verifier reports as a "function type mismatch" when it notices and which otherwise returns an arbitrary answer
/// (`allSatisfy` false over one silent add, a filter that kept every add). Each reading here is an ordinary function,
/// compiled as production code is, so the tests read the same answer on every run.
extension [CenterAdd] {
    /// The adds of `kind`, in order.
    func of(_ kind: PresentedKind) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.kind == kind {
            found.append(add)
        }
        return found
    }

    /// The adds of an event's notification or a room's summary, in order: what a message's sound comes with.
    var messagesAndSummaries: [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.kind == .event || add.kind == .summary {
            found.append(add)
        }
        return found
    }

    /// The adds whose text contains `text`.
    func containing(_ text: String) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.text.contains(text) {
            found.append(add)
        }
        return found
    }

    /// The adds of `category`.
    func ofCategory(_ category: NotificationCategory) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.request.category == category {
            found.append(add)
        }
        return found
    }

    /// Every add's sound, in order.
    var sounds: [NotificationSound] {
        var found: [NotificationSound] = []
        for add in self {
            found.append(add.request.sound)
        }
        return found
    }

    /// Every add's interruption, in order.
    var interruptions: [Interruption] {
        var found: [Interruption] = []
        for add in self {
            found.append(add.request.interruption)
        }
        return found
    }

    /// The presenters that added them.
    var presenters: Set<String> {
        var found: Set<String> = []
        for add in self {
            found.insert(add.presenter)
        }
        return found
    }

    /// Each summary identifier's latest add.
    var latestSummaries: [CenterAdd] {
        var latest: [NotificationIdentifier: CenterAdd] = [:]
        for add in self where add.kind == .summary {
            latest[add.request.identifier] = add
        }
        return Array(latest.values)
    }

    /// The first add of a placeholder or of a summary: what a catch-up of undecryptable messages shows.
    var firstPlaceholderOrSummary: CenterAdd? {
        for add in self where (add.kind == .event && add.request.category == .placeholder) || add.kind == .summary {
            return add
        }
        return nil
    }

    /// The identifier and text of each add that alerts, in order.
    var alertingPresentations: [String] {
        var found: [String] = []
        for add in self where add.alerts {
            found.append("\(add.request.identifier.rawValue) \(add.text)")
        }
        return found
    }
}

extension [String: [CenterAdd]] {
    /// Every add of every text.
    var allAdds: [CenterAdd] {
        var found: [CenterAdd] = []
        for adds in values {
            found += adds
        }
        return found
    }
}

/// Readings of a scenario's messages by their texts.
enum RigTexts {
    /// Whether no text of `texts` has an event add in `byText`.
    static func noneShown(_ texts: [String], in byText: [String: [CenterAdd]]) -> Bool {
        for text in texts where byText[text] != nil {
            return false
        }
        return true
    }

    /// The most texts of one room that have an event add in `byText`.
    static func mostShownInARoom(_ rooms: [[String]], in byText: [String: [CenterAdd]]) -> Int {
        var most = 0
        for texts in rooms {
            var shown = 0
            for text in texts where byText[text] != nil {
                shown += 1
            }
            most = Swift.max(most, shown)
        }
        return most
    }

    /// Every text of `rooms`, room after room.
    static func flat(_ rooms: [[String]]) -> [String] {
        var all: [String] = []
        for texts in rooms {
            all += texts
        }
        return all
    }

    /// The texts of `prefix`'s first `count` burst messages.
    static func burst(_ prefix: String, count: Int) -> [String] {
        var texts: [String] = []
        for index in 0..<count {
            texts.append(BurstText.text(prefix, index))
        }
        return texts
    }
}

extension RigSends {
    /// Every text, room after room.
    var allTexts: [String] {
        RigTexts.flat(texts)
    }

    /// The events `mentions` names: message `mentions[r]` of room `r`.
    func events(at mentions: [Int: Int]) -> [EventId] {
        var found: [EventId] = []
        for (room, index) in mentions.sorted(by: Self.byRoom) {
            found.append(events[room][index])
        }
        return found
    }

    /// Whether each mention of `mentions` is notified once: its one candidate shown with an event add, or summarised
    /// while the center holds a summary.
    func mentionsNotifiedOnce(_ mentions: [Int: Int], store: StoreRows, byText: [String: [CenterAdd]], summariesShown: Bool) throws -> [Bool] {
        var outcomes: [Bool] = []
        for (room, index) in mentions.sorted(by: Self.byRoom) {
            let states = try store.candidateStates(of: events[room][index])
            let shown = states == [CandidateCode.shown] && byText[texts[room][index]]?.identifiers.count == 1
            outcomes.append(shown || (states == [CandidateCode.summarised] && summariesShown))
        }
        return outcomes
    }

    /// Room order of a mention table.
    private static func byRoom(_ left: (key: Int, value: Int), _ right: (key: Int, value: Int)) -> Bool {
        left.key < right.key
    }
}

extension StoreRows {
    /// The candidate state codes of each of `events`.
    func candidateStates(of events: [EventId]) throws -> [[Int64]] {
        var states: [[Int64]] = []
        for event in events {
            states.append(try candidateStates(of: event))
        }
        return states
    }

    /// The arrival codes of each of `events`.
    func arrivals(of events: [EventId]) throws -> [[Int64]] {
        var arrivals: [[Int64]] = []
        for event in events {
            arrivals.append(try self.arrivals(of: event))
        }
        return arrivals
    }

    /// The room-total notification and highlight counts of each of `rooms`, absent for a room without any.
    func notifyAndHighlightCounts(of rooms: [RoomId]) throws -> RoomCountColumns {
        var notify: [Int64?] = []
        var highlight: [Int64?] = []
        for room in rooms {
            let counts = try counts(of: room)
            notify.append(counts?.notify)
            highlight.append(counts?.highlight)
        }
        return RoomCountColumns(notify: notify, highlight: highlight)
    }
}

/// The notification and highlight counts of several rooms, in room order.
struct RoomCountColumns: Sendable, Equatable {
    /// `room_unread.notify` of each room.
    let notify: [Int64?]
    /// `room_unread.highlight` of each room.
    let highlight: [Int64?]
}

/// The split of PN-S5's messages by their candidates.
struct OutageSplit: Sendable, Equatable {
    /// Indices of live candidates.
    let live: [Int]
    /// Indices of live candidates shown with exactly one event add.
    let liveAddedOnce: [Int]
    /// Indices of catch-up candidates shown individually.
    let caughtUpShown: [Int]
    /// Indices of catch-up candidates summarised.
    let caughtUpSummarised: [Int]

    /// The split of the messages whose candidates have `arrivals` and `states`, their adds in `byText` under `texts`.
    init(arrivals: [[Int64]], states: [[Int64]], texts: [String], byText: [String: [CenterAdd]]) {
        var live: [Int] = []
        var liveAddedOnce: [Int] = []
        var caughtUpShown: [Int] = []
        var caughtUpSummarised: [Int] = []
        for index in arrivals.indices {
            if arrivals[index] == [ArrivalCode.live] {
                live.append(index)
                if states[index] == [CandidateCode.shown] && byText[texts[index]]?.identifiers.count == 1 {
                    liveAddedOnce.append(index)
                }
            } else if arrivals[index] == [ArrivalCode.catchUp] {
                if states[index] == [CandidateCode.shown] {
                    caughtUpShown.append(index)
                } else if states[index] == [CandidateCode.summarised] {
                    caughtUpSummarised.append(index)
                }
            }
        }
        self.live = live
        self.liveAddedOnce = liveAddedOnce
        self.caughtUpShown = caughtUpShown
        self.caughtUpSummarised = caughtUpSummarised
    }
}

extension HostRig {
    /// The role of every member launched so far, in launch order.
    var memberRoles: [HostRole] {
        var roles: [HostRole] = []
        for member in members {
            roles.append(member.role)
        }
        return roles
    }
}

extension MemoryHomeserver {
    /// The `/sync`s with no `since` that arrived after the first `skipping` `/sync`s: skeletons and bootstrap chunks.
    func sincelessSyncs(after skipping: Int) -> [ServerExchange] {
        var found: [ServerExchange] = []
        for exchange in exchanges(matching: .sync).dropFirst(skipping) where exchange.request.queryValue("since") == nil {
            found.append(exchange)
        }
        return found
    }
}

extension RigHost {
    /// Every health state the member reported, in order.
    var healthReports: [String] {
        var reports: [String] = []
        for event in events(named: "health") {
            if let health = try? event.data.decode(String.self, at: "health") {
                reports.append(health)
            }
        }
        return reports
    }
}

extension [String] {
    /// Whether any element starts with `prefix`.
    func anyHasPrefix(_ prefix: String) -> Bool {
        for element in self where element.hasPrefix(prefix) {
            return true
        }
        return false
    }

    /// Whether any element contains `text`.
    func anyContains(_ text: String) -> Bool {
        for element in self where element.contains(text) {
            return true
        }
        return false
    }
}
