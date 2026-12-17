import FabricAPI
import FabricCore
@testable import FabricNet
import Foundation
import Testing

/// The concurrency slots of `RateClassGate` driven directly, so issue and arrival can be interleaved with a
/// release at a chosen point.
struct SlotGateTests {
    /// The long poll, two rooms' read receipts and markers, and a page of history
    /// can occupy six HTTP/1 connections. An admitted send must still be able to start.
    @Test func apiTransportDoesNotQueueAnAdmittedSendBehindBackgroundTraffic() async throws {
        let gate = RateClassGate()
        let scope = RequestScope.account(try AccountKey("0123456789abcdef0123456789abcdef"))
        let classes: [RateClass] = [.sync, .send, .send, .send, .send, .pagination, .send]
        var held: [SlotGrant] = []
        defer { for grant in held { gate.release(grant) } }

        for kind in classes {
            held.append(try await gate.acquire(SlotKey(scope: scope, rateClass: kind), priority: .userInitiated))
        }
        let api = URLSessionTransport.configuration(for: .api, userAgent: "Test")
        let transfer = URLSessionTransport.configuration(for: .transfer, userAgent: "Test")

        #expect(api.httpMaximumConnectionsPerHost >= held.count)
        #expect(transfer.httpMaximumConnectionsPerHost == 10)
    }

    /// A photo without a thumbnail shares its transfer with the grid. Opening it
    /// before or after that transfer reaches the queue must unlock the main slot.
    @Test(arguments: [RequestPriority.prefetch, .visible], [false, true])
    func openingAQueuedTilePromotesItsOwnTicket(priority: RequestPriority, early: Bool) async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .mediaDownload)
        var held: [SlotGrant] = []
        for _ in 0..<2 { held.append(try await gate.acquire(key, priority: .prefetch)) }
        for _ in 0..<5 { held.append(try await gate.acquire(key, priority: .visible)) }
        let first = try await gate.acquire(key, priority: .userInitiated)
        let opening = DownloadOpening()
        if early { opening.open() }
        let mark = gate.queueChanges.generation
        let tile = Task { try await gate.acquire(key, priority: priority, opening: opening) }
        defer { tile.cancel() }
        await gate.queueChanges.wait(since: mark)

        gate.release(first)
        if !early {
            opening.promote(to: .visible)
            #expect(gate.queued(key) == 1, "Scrolling into view must leave the open-photo slot free")
            opening.open()
        }
        let running = gate.running(key)
        let queued = gate.queued(key)
        for grant in held { gate.release(grant) }
        let photo = try await tile.value
        gate.release(photo)
        opening.open()

        #expect(running == 8)
        #expect(queued == 0)
        #expect(photo.lane == .main)
        #expect(gate.running(key) == 0)
    }

    @Test(arguments: [false, true])
    func scrollingAPrefetchIntoViewUsesAVisibleSlot(early: Bool) async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .mediaDownload)
        let first = try await gate.acquire(key, priority: .prefetch)
        let second = try await gate.acquire(key, priority: .prefetch)
        let opening = DownloadOpening()
        if early { opening.promote(to: .visible) }
        let mark = gate.queueChanges.generation
        let tile = Task { try await gate.acquire(key, priority: .prefetch, opening: opening) }
        await gate.queueChanges.wait(since: mark)
        if !early { opening.promote(to: .visible) }

        #expect(gate.running(key) == 3)
        gate.release(first)
        gate.release(second)
        let grant = try await tile.value
        #expect(grant.lane == .main)
        gate.release(grant)
    }

    /// A late open cannot take a slot after a tile has been cancelled.
    @Test func openingAWithdrawnTileDoesNotAdmitAnotherTile() async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .mediaDownload)
        var held: [SlotGrant] = []
        for _ in 0..<5 { held.append(try await gate.acquire(key, priority: .visible)) }
        let opening = DownloadOpening()
        let mark = gate.queueChanges.generation
        let tile = Task { try await gate.acquire(key, priority: .visible, opening: opening) }
        await gate.queueChanges.wait(since: mark)
        tile.cancel()
        let cancelled = try? await tile.value
        let nextMark = gate.queueChanges.generation
        let next = Task { try await gate.acquire(key, priority: .visible) }
        defer { next.cancel() }
        await gate.queueChanges.wait(since: nextMark)

        opening.open()
        let queued = gate.queued(key)
        for grant in held { gate.release(grant) }
        gate.release(try await next.value)

        #expect(cancelled == nil)
        #expect(queued == 1)
        #expect(gate.running(key) == 0)
    }

    /// Scrolling can queue more thumbnails than fit in the pool. Opening the next
    /// photo must not wait behind a thumbnail even when both prefetch slots are in use.
    @Test func aFullGalleryStillLetsTheReaderOpenAPhoto() async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .mediaDownload)
        var held: [SlotGrant] = []
        for _ in 0..<2 { held.append(try await gate.acquire(key, priority: .prefetch)) }
        for _ in 0..<5 { held.append(try await gate.acquire(key, priority: .visible)) }
        let first = try await gate.acquire(key, priority: .userInitiated)
        let mark = gate.queueChanges.generation
        let waiting = Task { try await gate.acquire(key, priority: .visible) }
        defer { waiting.cancel() }
        await gate.queueChanges.wait(since: mark)

        gate.release(first)
        let queued = gate.queued(key)
        let photo = queued == 1 ? try await gate.acquire(key, priority: .userInitiated) : nil
        let full = gate.running(key)
        if let photo { gate.release(photo) }
        gate.release(held.removeLast())
        let thumbnail = try await waiting.value
        gate.release(thumbnail)
        for grant in held { gate.release(grant) }

        #expect(queued == 1)
        #expect(photo != nil)
        #expect(full == 8)
        #expect(gate.running(key) == 0)
        #expect(gate.queued(key) == 0)
    }

    /// History sync and notification fills both paginate. When they queue behind an open
    /// message, releasing that message must leave room for the reader's next jump or scroll.
    @Test(arguments: [RequestPriority.maintenance, .prefetch])
    func paginationKeepsRoomForTheReader(_ background: RequestPriority) async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .pagination)
        let history = try await gate.acquire(key, priority: .maintenance)
        let notifications = try await gate.acquire(key, priority: .prefetch)
        let more = try await gate.acquire(key, priority: .maintenance)
        let message = try await gate.acquire(key, priority: .userInitiated)
        let mark = gate.queueChanges.generation
        let waiting = Task { try await gate.acquire(key, priority: background) }
        defer { waiting.cancel() }
        await gate.queueChanges.wait(since: mark)

        gate.release(message)
        let queued = gate.queued(key)
        let visible = queued == 1 ? try await gate.acquire(key, priority: .visible) : nil
        let full = gate.running(key)
        if let visible { gate.release(visible) }
        gate.release(history)
        let resumed = try await waiting.value
        gate.release(resumed)
        gate.release(more)
        gate.release(notifications)

        #expect(queued == 1)
        #expect(visible != nil)
        #expect(full == 4)
        #expect(gate.queued(key) == 0)
        #expect(gate.running(key) == 0)
    }

    /// A ticket issued while its pool still held a slot, whose caller arrives only after that slot was
    /// returned and the idle pool dropped, never shares its number with a later request: the running count
    /// stays equal to the holders, at the class's capacity, and one holder leaving frees exactly one slot.
    @Test func releaseBetweenIssueAndArrivalNeverReusesATicket() async throws {
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .fetch)
        let first = try await gate.acquire(key, priority: .visible)
        let lateTicket = gate.issueTicket(key)

        gate.release(first)
        let late = try await gate.wait(for: lateTicket, priority: .visible)
        var held = [late]
        for _ in 1..<6 {
            held.append(try await gate.acquire(key, priority: .visible))
        }
        let runningWhenFull = gate.running(key)
        gate.release(late)
        let runningAfterLateLeaves = gate.running(key)

        #expect(runningWhenFull == 6)
        #expect(Set(held.map(\.ticket)).count == 6)
        #expect(runningAfterLateLeaves == 5)
    }
}
