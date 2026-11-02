package import FabricCore
package import FabricStore

/// The readiness wait of a whole member list read planned while a stream delta of its room is being applied in state
/// parts (DC 6.4 step 5a, 6.7): no read is planned then (`MemberFetchPlan.planned`), since the stored position is still
/// the one before the delta and the answer would be older than the member keys its earlier parts wrote. The read waits
/// for the response to be applied instead of giving up, so a list the user opened during the parts still completes.
///
/// The wait ends when the stored position moves, not when the room's final part takes the coverage the parts kept: the
/// final part may commit in an earlier unit than the response's last, which alone writes the position, and a read
/// planned in between would still be answered at the position before the delta (DC 6.7's remaining window). A write
/// of the position also empties `room_parts_coverage`. Like `SendGate`'s wait, it writes nothing, parks nothing and is
/// bounded: a wait that ends at the bound lets the step look again and wait again (a response interrupted between its
/// units leaves the position where it was until the stream requests it again).
///
/// ```swift
/// let parts = StatePartsWait(readers: readers, feed: feed, time: time)
/// try kinds.register(LoadMembersKind(sender: coordinator, account: key, paths: store.paths, parts: parts))
/// ```
package struct StatePartsWait: Sendable {
    /// The longest wait before the step looks again.
    static let bound = Duration.seconds(30)

    /// Reader snapshots of the account store.
    private let readers: ReaderPool
    /// The owner's change feed.
    private let feed: ChangeFeed
    /// The clocks the bound is measured on.
    private let time: TimeSource

    /// A wait over `readers`, woken by every commit of `feed`, bounded on `time`'s continuous clock.
    package init(readers: ReaderPool, feed: ChangeFeed, time: TimeSource) {
        self.readers = readers
        self.feed = feed
        self.time = time
    }

    /// Returns at once when no stream delta of `room` is being applied in state parts; otherwise once a commit moved the
    /// stored position from the one the parts were applied at, or after the bound. Every commit wakes it, since the
    /// commit that writes the position may change nothing else; the subscription is taken before the first read, so a
    /// commit between the read and the wait still wakes it, and a read that fails ends the wait (the step then looks for
    /// itself).
    func awaitEnd(of room: RoomId) async {
        let subscription = feed.subscribeToEveryCommit()
        let readers = self.readers
        let look: @Sendable () async -> PartsLook? = {
            try? await readers.read({ snapshot throws(StoreFailure) -> PartsLook in
                let applying: Bool
                if case .interned(let nid) = try snapshot.lookup(room) {
                    applying = try PartsCoverageStore.holds(nid: nid, in: snapshot)
                } else {
                    applying = false
                }
                return PartsLook(applying: applying, position: try snapshot.streamPosition())
            }).value
        }
        guard let start = await look(), start.applying else {
            return
        }
        await SendRace.first(within: Self.bound, time: time) {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                guard let now = await look(), now.position == start.position else {
                    return
                }
            }
        }
    }
}

/// What one snapshot shows of a room's state parts.
private struct PartsLook: Sendable {
    /// Whether a stream delta of the room is being applied in state parts (`PartsCoverageStore.holds`).
    let applying: Bool
    /// The stored stream position.
    let position: StoredStreamPosition
}
