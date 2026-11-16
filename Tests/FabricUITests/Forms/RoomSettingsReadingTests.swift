import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestTime
import Observation
import Testing

@testable import FabricUI

/// The Settings tab's settings follow the room's readings in every state, and a change the form saved stays shown until
/// a reading holds it (DESIGN 3.18.1): the store holds a saved change only once the server's answer is synced, so a
/// reading that began before the save, or that the sync has not reached, still holds the value before it.
@MainActor
@Suite
struct RoomSettingsReadingTests {
    /// The room.
    nonisolated static let room = try! RoomId("!plans:example.org")
    /// The settings when the form opened.
    nonisolated static let opened = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)

    /// Alice renames the room to "Ideas"; a reading taken before her change landed (still "Plans") keeps "Ideas" shown,
    /// with Bob's topic from the same reading; the reading that holds "Ideas" ends her change; a later rename by Bob
    /// ("Ideas 2026") shows, never overlaid by hers.
    @Test func aStaleReadingNeverHidesAnAppliedChange() async {
        // Arrange
        let model = RoomSettingsModel(room: Self.room, settings: Self.opened, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        model.save(Self.opened.with(name: "Ideas"))
        await model.settled()

        // Act
        model.update(Self.opened.with(topic: "Quarterly"))
        let stale = model.settingsShown
        model.update(Self.opened.with(name: "Ideas").with(topic: "Quarterly"))
        let seen = model.settingsShown
        model.update(Self.opened.with(name: "Ideas 2026").with(topic: "Quarterly"))
        let renamedElsewhere = model.settingsShown

        // Assert
        #expect(stale.name == "Ideas")
        #expect(stale.topic == "Quarterly")
        #expect(seen.name == "Ideas")
        #expect(renamedElsewhere.name == "Ideas 2026")
    }

    /// Alice renames the room to "Ideas" while a message she sent was refused, so the rename waits behind it (DESIGN
    /// 3.12.3): the tab shows the server's "Plans" while it is stuck, not her rename; once nothing is stuck (the message
    /// deleted) and no reading holds "Ideas" yet, her rename shows again, and the reading that holds it ends it.
    @Test func aStuckRenameShowsTheServersNameUntilItGoes() async {
        // Arrange
        let model = RoomSettingsModel(room: Self.room, settings: Self.opened, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        model.save(Self.opened.with(name: "Ideas"))
        await model.settled()

        // Act
        model.update(Self.opened, changesStuck: true)
        let stuck = model.settingsShown
        model.update(Self.opened, changesStuck: false)
        let unstuck = model.settingsShown
        model.update(Self.opened.with(name: "Ideas"), changesStuck: false)
        model.update(Self.opened, changesStuck: false)
        let afterSeen = model.settingsShown

        // Assert
        #expect(stuck.name == "Plans")
        #expect(unstuck.name == "Ideas")
        #expect(afterSeen.name == "Plans", "once seen, the rename is no longer laid over a later reading")
    }

    /// While a save's result shows, a reading changes `settingsShown` and notifies its observers (the tab redraws), and
    /// the state stays the result.
    @Test func aReadingUnderASavedResultIsObserved() async {
        // Arrange
        let model = RoomSettingsModel(room: Self.room, settings: Self.opened, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        model.save(Self.opened.with(topic: "Quarterly"))
        await model.settled()
        let reports = ShownReports()
        reports.watch(model)

        // Act
        model.update(Self.opened.with(name: "Plans 2026").with(topic: "Quarterly"))

        // Assert
        #expect(reports.count == 1)
        #expect(model.settingsShown.name == "Plans 2026")
        #expect(model.state == .saved([RoomSettingResult(change: .topic("Quarterly"), outcome: .applied)]))
    }
}

/// Counts the reports of `settingsShown`'s changes.
@MainActor
private final class ShownReports {
    /// The reports so far.
    private(set) var count = 0

    /// Reads `model.settingsShown` and registers for its next change.
    func watch(_ model: RoomSettingsModel) {
        withObservationTracking {
            _ = model.settingsShown
        } onChange: { [self] in
            MainActor.assumeIsolated {
                count += 1
            }
        }
    }
}
