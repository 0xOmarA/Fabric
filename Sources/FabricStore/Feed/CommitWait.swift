internal import FabricCore
/// Waits for something the store will hold after a later commit: it reads once, then again at every commit an account's
/// UI feed carries (the relay keeps that feed moving whoever owns the store), until the read finds what it looks for.
///
/// No timer is involved: an answer arrives with the commit that made it, and a wait that nobody needs any more ends with
/// its task's cancellation. It lives next to `ChangeFeed` so that FabricTestStore can add the test form that fails at
/// once when the work is idle (`until(feed:idle:_:)`) to the same type (CR-W13-28).
///
/// ```swift
/// let flow = await CommitWait.until(feed: surface.feed) { await newFlow() }
/// ```
package enum CommitWait {
    /// The first non-nil result of `read`, called now and after each commit of `feed`; nil when the calling task is
    /// cancelled or the feed ends first.
    package static func until<Value: Sendable>(feed: ChangeFeed, _ read: @Sendable () async -> Value?) async -> Value? {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            if let value = await read() {
                return value
            }
            guard await wakeups.next() != nil else {
                return nil
            }
            _ = subscription.drain()
        }
        return nil
    }
}
