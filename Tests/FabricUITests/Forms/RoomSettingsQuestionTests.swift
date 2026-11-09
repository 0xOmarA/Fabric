import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestTime
import Testing

@testable import FabricUI

/// A save waiting on its question (Turn On Encryption, Stop Allowing Guests) while the room's settings change under it,
/// as another member's change reaches the open Settings tab: confirming sends only the change the user asked for, never
/// the settings the form read before as changes of its own.
@MainActor
struct RoomSettingsQuestionTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")
    /// The settings the form opened with.
    nonisolated private static let opened = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .publicRoom, history: .shared, encrypted: false, guests: .allowed)
    /// The same room after another member closed it to invited people, hid its history and renamed it.
    nonisolated private static let changedByOthers = RoomSettings(
        name: "Plans 2026", topic: "Weekly", joinRule: .invite, history: .joined, encrypted: false, guests: .allowed)

    /// Turn On Encryption is asked; another member's change arrives; the user confirms. Only encryption is sent, and the
    /// form then shows the other member's settings with encryption on.
    @Test func confirmingEncryptionSendsOnlyEncryptionOverAnotherMembersChange() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.opened, editor: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.save(model.settingsShown.with(encrypted: true))
        let asked = model.state
        model.update(Self.changedByOthers)
        model.confirmEncryption()
        await model.settled()
        let saved = model.state
        model.dismiss()

        // Assert
        #expect(asked == .confirmingEncryption(Self.opened.with(encrypted: true)))
        #expect(gateways.asked == ["apply \(RoomSettingChange.enableEncryption)"])
        #expect(saved == .saved([RoomSettingResult(change: .enableEncryption, outcome: .applied)]))
        #expect(model.state == .editing(Self.changedByOthers.with(encrypted: true)))
    }

    /// A guest is asked before it stops allowing guests; another member's change arrives; it confirms. Only guest access
    /// is sent.
    @Test func confirmingGuestsOffSendsOnlyGuestAccessOverAnotherMembersChange() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"]))))
        let model = RoomSettingsModel(room: Self.room, settings: Self.opened, editor: gateways, capabilities: guest, time: ManualTimeSource().timeSource)

        // Act
        model.save(model.settingsShown.with(guests: .notAllowed))
        let asked = model.state
        model.update(Self.changedByOthers)
        model.confirmGuestsOff()
        await model.settled()
        let saved = model.state

        // Assert
        #expect(asked == .confirmingGuestsOff(Self.opened.with(guests: .notAllowed)))
        #expect(gateways.asked == ["apply \(RoomSettingChange.guests(.notAllowed))"])
        #expect(saved == .saved([RoomSettingResult(change: .guests(.notAllowed), outcome: .applied)]))
    }
}
