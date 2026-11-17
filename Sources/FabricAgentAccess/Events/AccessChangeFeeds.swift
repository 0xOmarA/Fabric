package import FabricCore
package import FabricMCP
internal import Synchronization

/// The change feeds `AccessServer.changes` hands each listen stream and legacy session (agent access 3.3, 4.7, 8.6), by
/// connection: every route that pushes a change (a step's elicitation completing, a subscribed resource changing, a
/// list changing) yields into the feeds of the connections it concerns. A feed leaves the table in its stream's
/// termination handler, which runs synchronously when the consumer is cancelled or releases the stream, so the count is
/// exact the moment a stream ends and a long-lived agent holds only the feeds open now.
///
/// `resources/updated` is coalesced per feed to one per URI per second (8.4): the first update of a URI goes at once,
/// later ones within that URI's second fold into one sent when the second ends, on the injected clock.
package final class AccessChangeFeeds: Sendable {
    /// The shortest time between two updates of one URI on one feed.
    package static let updateInterval = Duration.seconds(1)

    /// The feeds and the last number given.
    private let table = Mutex(FeedTable())
    /// The clock the update window runs on.
    private let clock: OpenedClock
    /// The activity the trailing updates run in.
    private let activity: Activity

    /// A registry on `time`'s continuous clock.
    package init(time: TimeSource) {
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
    }

    /// A new feed of `principal` on `connection` for `interest`, held until its stream ends; `channel` when the connection
    /// is a Claude Code channel connection (`--claude-channel`), whose feed takes channel pushes (8.7).
    package func open(on connection: Int, principal: PeerMeasurement, interest: ChangeInterest, channel: Bool = false) -> OpenedFeed {
        let pair = TrackedStream<ServerChange>.makeStream()
        let number = table.withLock { table -> UInt64 in
            table.last &+= 1
            table.feeds[table.last] = FeedEntry(
                connection: connection, principal: principal, interest: interest, continuation: pair.continuation, listing: nil, sent: [:], pending: [],
                shown: [], channel: channel, throttle: ChannelThrottle(), endedByArrival: [])
            return table.last
        }
        pair.continuation.onTermination = { [weak self] _ in self?.close(number) }
        return OpenedFeed(id: FeedID(number: number), stream: pair.stream)
    }

    /// The feeds open now.
    package var open: [FeedView] {
        table.withLock { table in
            table.feeds.map {
                FeedView(
                    id: FeedID(number: $0.key), connection: $0.value.connection, principal: $0.value.principal, interest: $0.value.interest,
                    channel: $0.value.channel)
            }
                .sorted { $0.id.number < $1.id.number }
        }
    }

    /// How many feeds are held.
    package var count: Int {
        table.withLock { $0.feeds.count }
    }

    /// Yields `change` to every feed of `connection`.
    package func yield(_ change: ServerChange, toConnection connection: Int) {
        let targets = table.withLock { table in table.feeds.values.filter { $0.connection == connection }.map(\.continuation) }
        for continuation in targets {
            _ = continuation.yield(change)
        }
    }

    /// Yields `change` to feed `id`.
    package func yield(_ change: ServerChange, to id: FeedID) {
        let continuation = table.withLock { $0.feeds[id.number]?.continuation }
        _ = continuation?.yield(change)
    }

    /// Records feed `id`'s listing key and answers the one it replaced (`nil` the first time).
    package func setListing(_ key: ListingKey, of id: FeedID) -> ListingKey?? {
        table.withLock { table -> ListingKey?? in
            guard var entry = table.feeds[id.number] else {
                return .none
            }
            let earlier = entry.listing
            entry.listing = key
            table.feeds[id.number] = entry
            return .some(earlier)
        }
    }

    /// Sends `resources/updated` for `uri` on feed `id` at once, or folds it into the update sent when the URI's
    /// second ends.
    package func updated(_ uri: ResourceURI, on id: FeedID) {
        let now = clock.now
        let decision = table.withLock { table -> UpdateDecision in
            guard var entry = table.feeds[id.number] else {
                return .gone
            }
            if let last = entry.sent[uri.text], now < last.advanced(by: Self.updateInterval) {
                let first = entry.pending.insert(uri.text).inserted
                table.feeds[id.number] = entry
                return first ? .scheduleAt(last.advanced(by: Self.updateInterval)) : .folded
            }
            entry.sent[uri.text] = now
            table.feeds[id.number] = entry
            return .send(entry.continuation)
        }
        switch decision {
        case .gone, .folded:
            return
        case .send(let continuation):
            _ = continuation.yield(.resourceUpdated(uri: uri.text))
        case .scheduleAt(let due):
            let clock = clock
            activity.root("access.feeds.trailingUpdate") { [weak self] in
                do {
                    try await clock.sleep(until: due)
                } catch {
                    return
                }
                self?.flush(uri, on: id)
            }
        }
    }

    /// Whether feed `id` may carry a channel push of the event at `position` in `conversation` now (8.7): within its
    /// throttle the push goes, carrying how many pushes were folded since the last one and where the first of them was;
    /// over a bound it is folded into the next push. `nil` when the feed ended.
    package func admitPush(on id: FeedID, account: AccountKey, conversation: RoomId?, position: EventPosition) -> ChannelAdmission? {
        let now = clock.now
        return table.withLock { table -> ChannelAdmission? in
            guard var entry = table.feeds[id.number] else {
                return nil
            }
            let admission = entry.throttle.admit(account: account, conversation: conversation, position: position, now: now)
            table.feeds[id.number] = entry
            return admission
        }
    }

    /// Records which of feed `id`'s subscribed URIs its client's grant shows now, and answers the ones it showed before.
    package func replaceShown(_ shown: Set<String>, of id: FeedID) -> Set<String> {
        table.withLock { table -> Set<String> in
            guard var entry = table.feeds[id.number] else {
                return []
            }
            let earlier = entry.shown
            entry.shown = shown
            table.feeds[id.number] = entry
            return earlier
        }
    }

    /// Ends feed `id`'s subscription to `uri`, which its client's grant now hides (4.6): one final `resources/updated`
    /// goes at once, any folded update of it is dropped, and the URI leaves the feed's interest, so no later change routes
    /// to it. A feed that listens to every resource (a listen stream) keeps its interest: its acknowledgement never
    /// promised when updates come (12.2). Answers whether the subscription was ended.
    package func endSubscription(_ uri: String, on id: FeedID) -> Bool {
        let continuation = table.withLock { table -> TrackedStream<ServerChange>.Continuation? in
            guard var entry = table.feeds[id.number], case .only(let uris) = entry.interest.resources, uris.contains(uri) else {
                return nil
            }
            entry.interest = ChangeInterest(lists: entry.interest.lists, resources: .only(uris.filter { $0 != uri }))
            entry.pending.remove(uri)
            table.feeds[id.number] = entry
            return entry.continuation
        }
        guard let continuation else {
            return false
        }
        _ = continuation.yield(.resourceUpdated(uri: uri))
        return true
    }

    /// Ends feed `id`'s subscription to `uri`, whose conversation an arrival hid (4.10 "Mid-session": the arrival that
    /// turns encryption on, under a grant without encrypted conversations): one final `resources/updated` goes at once,
    /// any folded update of it is dropped, and none follows. A feed that names its URIs ends it as a narrowing does
    /// (`endSubscription`), only while its client's grant showed it, `uri` as the feed named it; a feed of every resource
    /// (a legacy session, which passes on only the updates of the URIs it subscribed to, and keeps no record here of
    /// which) gets the update of the canonical `uri` once, since a room never turns encryption off. The hub flags only
    /// the `m.room.encryption` the store took the room's encryption settings from (`ArrivalFacts.turnsEncryptionOn`),
    /// read from the store and never from `unsigned.prev_content`, so the room was not encrypted before it, and the push
    /// routes hide a room from a grant covering its account only for its encryption: the grant could see the room until
    /// this arrival. One exception: a room created with encryption in its initial state, whose `m.room.encryption`
    /// follows the account's own join, was never shown by a grant without encrypted conversations, and a legacy session
    /// that already names its URI still gets this one update (4.10). Answers whether the update went.
    package func endHiddenByArrival(_ uri: String, on id: FeedID) -> Bool {
        let continuation = table.withLock { table -> TrackedStream<ServerChange>.Continuation? in
            guard var entry = table.feeds[id.number] else {
                return nil
            }
            switch entry.interest.resources {
            case .only(let uris):
                guard uris.contains(uri), entry.shown.remove(uri) != nil else {
                    return nil
                }
                entry.interest = ChangeInterest(lists: entry.interest.lists, resources: .only(uris.filter { $0 != uri }))
            case .every:
                guard entry.endedByArrival.insert(uri).inserted else {
                    return nil
                }
            }
            entry.pending.remove(uri)
            table.feeds[id.number] = entry
            return entry.continuation
        }
        guard let continuation else {
            return false
        }
        _ = continuation.yield(.resourceUpdated(uri: uri))
        return true
    }

    /// Sends the folded update of `uri` on feed `id`.
    private func flush(_ uri: ResourceURI, on id: FeedID) {
        let now = clock.now
        let continuation = table.withLock { table -> TrackedStream<ServerChange>.Continuation? in
            guard var entry = table.feeds[id.number], entry.pending.remove(uri.text) != nil else {
                return nil
            }
            entry.sent[uri.text] = now
            table.feeds[id.number] = entry
            return entry.continuation
        }
        _ = continuation?.yield(.resourceUpdated(uri: uri.text))
    }

    /// Feed `number` ended.
    private func close(_ number: UInt64) {
        table.withLock { table in
            table.feeds[number] = nil
        }
    }
}

/// One feed's identity in the registry.
package struct FeedID: Sendable, Hashable {
    /// Its number.
    let number: UInt64
}

/// A feed just opened.
package struct OpenedFeed: Sendable {
    /// Its identity.
    package let id: FeedID
    /// Its stream.
    package let stream: TrackedStream<ServerChange>
}

/// A feed as the routes see it.
package struct FeedView: Sendable {
    /// Its identity.
    package let id: FeedID
    /// Its connection.
    package let connection: Int
    /// The measured peer.
    package let principal: PeerMeasurement
    /// What it asked for.
    package let interest: ChangeInterest
    /// Whether it is a Claude Code channel connection's feed (8.7).
    package let channel: Bool
}

/// What the channel throttle decided for one push (agent access 8.7).
package enum ChannelAdmission: Sendable, Hashable {
    /// The push goes, with how many earlier pushes were folded into it and where the first of them was (the push's own
    /// position when none was).
    case send(folded: Int, from: EventPosition)
    /// Over a bound: folded into the next push.
    case folded
}

/// One channel connection's throttle (agent access 8.7): one push per conversation per 30 seconds, 20 per minute and
/// 200 per hour, on the injected clock; a push over any bound is folded into the next push's count.
struct ChannelThrottle: Sendable {
    /// The shortest time between two pushes of one conversation.
    static let perConversation = Duration.seconds(30)
    /// The most pushes in any minute.
    static let perMinute = 20
    /// The most pushes in any hour.
    static let perHour = 200

    /// When each conversation was last pushed.
    private var last: [String: ClockReading] = [:]
    /// When the pushes of the last hour went, oldest first.
    private var sent: [ClockReading] = []
    /// How many pushes were folded since the last one went.
    private var folded = 0
    /// Where the first folded push's event was, per account (a cursor is bound to one account).
    private var foldedFrom: [AccountKey: EventPosition] = [:]

    /// Decides the push of `account`'s event at `position` in `conversation` at `now`.
    mutating func admit(account: AccountKey, conversation: RoomId?, position: EventPosition, now: ClockReading) -> ChannelAdmission {
        sent.removeAll { !(now < $0.advanced(by: .seconds(3600))) }
        let key = account.rawValue + "|" + (conversation?.rawValue ?? "")
        let lastMinute = sent.count { now < $0.advanced(by: .seconds(60)) }
        let recent = last[key].map { now < $0.advanced(by: Self.perConversation) } ?? false
        guard !recent, lastMinute < Self.perMinute, sent.count < Self.perHour else {
            folded += 1
            foldedFrom[account] = foldedFrom[account] ?? position
            return .folded
        }
        last[key] = now
        sent.append(now)
        let admission = ChannelAdmission.send(folded: folded, from: foldedFrom[account] ?? position)
        folded = 0
        foldedFrom = [:]
        return admission
    }
}

/// What a feed's client was last listed (agent access 4.4 step 6, 8.6): its standing and the accounts and scopes of its
/// grants, so a change of any of them sends the list changes once.
package struct ListingKey: Sendable, Hashable {
    /// Whether the client is approved.
    package let approved: Bool
    /// Each granted account's scope and consented classes, as text.
    package let grants: [String]

    /// A key.
    package init(approved: Bool, grants: [String]) {
        self.approved = approved
        self.grants = grants
    }
}

/// The registry's table.
private struct FeedTable: Sendable {
    /// The feeds by number.
    var feeds: [UInt64: FeedEntry] = [:]
    /// The last number given.
    var last: UInt64 = 0
}

/// One feed.
private struct FeedEntry: Sendable {
    /// Its connection.
    let connection: Int
    /// The measured peer.
    let principal: PeerMeasurement
    /// What it asked for, less the URIs a narrowing hid (4.6).
    var interest: ChangeInterest
    /// Where changes go.
    let continuation: TrackedStream<ServerChange>.Continuation
    /// What its client was last listed.
    var listing: ListingKey?
    /// When each URI's last update went.
    var sent: [String: ClockReading]
    /// URIs folded into the next update.
    var pending: Set<String>
    /// The subscribed URIs its client's grant showed at the last change of access, so only a narrowing ends one.
    var shown: Set<String>
    /// Whether it is a Claude Code channel connection's feed.
    let channel: Bool
    /// Its channel pushes' throttle.
    var throttle: ChannelThrottle
    /// The URIs a feed of every resource got its final update of because an arrival hid their conversation.
    var endedByArrival: Set<String>
}

/// What one update does.
private enum UpdateDecision: Sendable {
    /// The feed ended.
    case gone
    /// Send now.
    case send(TrackedStream<ServerChange>.Continuation)
    /// Fold it and schedule the flush at this reading.
    case scheduleAt(ClockReading)
    /// Fold it into a flush already scheduled.
    case folded
}
