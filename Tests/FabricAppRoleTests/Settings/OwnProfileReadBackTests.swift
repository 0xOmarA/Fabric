@testable import FabricAppRole
import FabricAccount
import FabricCore
import FabricPresentation
import FabricStore
import Foundation
import Synchronization
import Testing

/// The read-back after the account's own change to its profile (`OwnProfileOccasion.readBack`): it never joins a read
/// that was under way before the write, whose answer may predate it. Opening Settings sends a read; the person turns
/// Share my time zone on while it is in flight; the write succeeds and its read-back waits for that read and then reads
/// again. Before, the read-back joined it and Settings showed the toggle off while the server shared the zone, with
/// nothing to correct it, since no member event carries the time zone.
@MainActor
struct OwnProfileReadBackTests {
    /// A read-back asked while an opening read is held waits for it, then reads again, and answers the second read;
    /// a plain read asked meanwhile still joins.
    @Test
    func aReadBackWaitsForTheReadUnderWayAndReadsAgain() async throws {
        // Arrange
        let server = HeldProfileServer()
        let reads = OwnProfileReads(feed: ChangeFeed(), read: { await server.read() }, stored: { nil }, activations: .notFollowed)
        let (joins, joined) = AsyncStream<Void>.makeStream()
        reads.joinedReadUnderWay = { joined.yield(()) }
        var arrivals = server.arrivals.makeAsyncIterator()
        var waiters = joins.makeAsyncIterator()
        async let opening = reads.read(.asked)
        _ = await arrivals.next()

        // Act
        async let readBack = reads.read(.readBack)
        async let joining = reads.read(.asked)
        let first: Void? = await waiters.next()
        let second: Void? = await waiters.next()
        server.release()
        let openingState = await opening
        let readBackState = await readBack
        let joiningState = await joining

        // Assert
        try #require(first != nil && second != nil, "the read-back and the plain read did not both wait for the opening read")
        #expect(openingState == .loaded(HeldProfileServer.before))
        #expect(joiningState == .loaded(HeldProfileServer.before))
        #expect(readBackState == .loaded(HeldProfileServer.after))
        #expect(server.count == 2)
    }
}

/// A profile server whose first read is held until `release()` and answers the profile from before the change; every
/// later read answers the profile after it.
final class HeldProfileServer: Sendable {
    /// Before the change: the time zone not shared.
    static let before = OwnProfile(displayName: "Me", avatar: nil, timeZone: .notShared)
    /// After it: the time zone shared.
    static let after = OwnProfile(displayName: "Me", avatar: nil, timeZone: .shared(TimeZone(identifier: "Europe/London") ?? .gmt))
    /// The held read, whether released, and the reads counted.
    private let state = Mutex<(waiting: CheckedContinuation<Void, Never>?, released: Bool, reads: Int)>((nil, false, 0))
    /// Where each read's arrival is told.
    private let sink: AsyncStream<Void>.Continuation
    /// One element per read that arrived.
    let arrivals: AsyncStream<Void>

    /// A server holding its first read.
    init() {
        (arrivals, sink) = AsyncStream<Void>.makeStream()
    }

    /// The reads that arrived.
    var count: Int {
        state.withLock { $0.reads }
    }

    /// One read: the first waits for `release()`; each read's arrival is told once it is held or answering.
    func read() async -> OwnProfileState {
        let first = state.withLock { state -> Bool in
            state.reads += 1
            return state.reads == 1
        }
        if first {
            await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
                let released = state.withLock { state -> Bool in
                    if !state.released {
                        state.waiting = held
                    }
                    return state.released
                }
                sink.yield(())
                if released {
                    held.resume()
                }
            }
        } else {
            sink.yield(())
        }
        return .loaded(first ? Self.before : Self.after)
    }

    /// Lets the held read answer.
    func release() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }
}
