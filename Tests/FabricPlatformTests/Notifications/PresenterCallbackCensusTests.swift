import FabricCore
import FabricNotify
import FabricPlatform
import Foundation
import Synchronization
import Testing
import UserNotifications

/// PN-S28b's presenter clause as an exact count (owner decision 18, docs/TESTING.md rule 3): the Objective-C objects
/// of the presenter's center calls, the request built for each add and the delivered requests read back, live no
/// longer than their call: the adapter keeps none of them. The center itself needs an application bundle, so the test
/// drives the presenter's callback adapter, the same functions the center's completion handlers run, and counts the
/// objects still alive by weak references. Whether the adapter's own autorelease pools drain is not observable here:
/// ARC hands these objects back without autoreleasing them, so that part of the clause stays reported only (PN-S28b).
struct PresenterCallbackCensusTests {
    /// A thousand add and delivered-list callbacks, run inside one autorelease pool as the center's callback queue runs
    /// them, leave no request alive, neither before that pool drains nor after it, and every delivered request reads
    /// back as Fabric's entry.
    @Test func aThousandPresenterCallbacksLeaveNoObjectiveCObjectAlive() throws {
        // Arrange
        let request = try NotificationFixture.request(category: .message, sound: .standard, interruption: .active, relevance: .other, marker: .plain)
        let census = WeakObjectCensus()
        let callbacks = 1_000

        // Act
        var entries = 0
        let aliveBeforeThePoolDrains = autoreleasepool {
            for _ in 0..<callbacks {
                let built = UserNotificationPresenter.notificationRequest(for: request)
                census.track(built)
                entries += UserNotificationPresenter.fabricEntries(of: [built]).count
            }
            return census.alive
        }
        let aliveAfterThePoolDrained = census.alive

        // Assert
        #expect(census.tracked == callbacks)
        #expect(entries == callbacks)
        #expect(aliveBeforeThePoolDrains == 0)
        #expect(aliveAfterThePoolDrained == 0)
    }
}

/// Weak references to the objects a test made, read back as a count of those still alive.
final class WeakObjectCensus: Sendable {
    /// The references, in the order tracked.
    private let references = Mutex<[WeakObject]>([])

    /// Tracks `object` without keeping it alive.
    func track(_ object: AnyObject) {
        references.withLock { $0.append(WeakObject(object)) }
    }

    /// How many objects were tracked.
    var tracked: Int {
        references.withLock { $0.count }
    }

    /// How many tracked objects are still alive.
    var alive: Int {
        references.withLock { $0.count { $0.object != nil } }
    }
}

/// One weak reference.
struct WeakObject: @unchecked Sendable {
    /// The object while it lives.
    weak var object: AnyObject?

    /// A weak reference to `object`.
    init(_ object: AnyObject) {
        self.object = object
    }
}
