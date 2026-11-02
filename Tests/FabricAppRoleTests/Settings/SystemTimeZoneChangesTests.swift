@testable import FabricAppRole
import FabricCore
import FabricTestTime
import Foundation
import Testing

/// The wait for the Mac's time zone to change, which keeps a shared `m.tz` current (owner decision 7): it is
/// registered while it waits, a posted change ends it, a cancellation ends it without one, and no observer stays
/// registered afterwards.
@MainActor
@Suite
struct SystemTimeZoneChangesTests {
    /// A posted `NSSystemTimeZoneDidChange` ends the wait as a change and removes its observer.
    @Test func aTimeZoneChangeEndsTheWait() async {
        // Arrange
        let time = ManualTimeSource()
        let center = NotificationCenter()
        let changes = SystemTimeZoneChanges(center: center)
        let next: @MainActor @Sendable () async -> TimeZoneWaitEnd = { await changes.next() }
        let waiting = time.activity.root("test.timeZone", operation: next)
        await time.settle()
        let observingWhileWaiting = changes.isObserving

        // Act
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        let end = await waiting.value

        // Assert
        #expect(observingWhileWaiting)
        #expect(end == .changed)
        #expect(changes.isObserving == false)
    }

    /// Cancelling the waiting task ends the wait without a change and removes its observer.
    @Test func cancellingTheWaitEndsItWithoutAChange() async {
        // Arrange
        let time = ManualTimeSource()
        let changes = SystemTimeZoneChanges(center: NotificationCenter())
        let next: @MainActor @Sendable () async -> TimeZoneWaitEnd = { await changes.next() }
        let waiting = time.activity.root("test.timeZone", operation: next)
        await time.settle()

        // Act
        waiting.cancel()
        let end = await waiting.value

        // Assert
        #expect(end == .cancelled)
        #expect(changes.isObserving == false)
    }
}
