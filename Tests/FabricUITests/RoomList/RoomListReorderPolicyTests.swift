import FabricCore
import FabricPresentation
import FabricTestTime
import FabricUI
import Testing

/// When the room list moves rows (ES 1.8.4): focus freezes moves, the pointer holds them at most 2 s, and a frozen
/// order keeps shown rows in place while new rows enter at their place.
struct RoomListReorderPolicyTests {
    /// The decision for each focus and pointer state: keyboard or accessibility focus freezes, the pointer alone holds
    /// until 2 s after the reorder became pending and then applies, and nothing at all applies at once.
    @Test func decisionFollowsFocusThenPointer() {
        // Arrange
        let pending = ManualTimeSource().timeSource.continuousNow
        var keyboard = RoomListReorderPolicy()
        keyboard.keyboard = .focused
        keyboard.pointer = .inside
        var accessibility = RoomListReorderPolicy()
        accessibility.accessibility = .focused
        var pointer = RoomListReorderPolicy()
        pointer.pointer = .inside
        let idle = RoomListReorderPolicy()

        // Act
        let decisions = [
            keyboard.decision(pendingSince: pending, at: pending + .seconds(10)),
            accessibility.decision(pendingSince: pending, at: pending),
            pointer.decision(pendingSince: pending, at: pending + .milliseconds(500)),
            pointer.decision(pendingSince: pending, at: pending + .seconds(2)),
            idle.decision(pendingSince: pending, at: pending),
        ]

        // Assert
        #expect(decisions == [.freeze, .freeze, .hold(until: pending + .seconds(2)), .apply, .apply])
    }
}
