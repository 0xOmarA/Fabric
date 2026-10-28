import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricUI

/// Room Settings follow ES 1.4.7's guest state-write rule (N03, CR-W12-74, DESIGN 3.18.11): every setting is a
/// `PUT /rooms/{roomId}/state`, which `guest_access.md` lists for guests only from v1.2, so the form offers no change to
/// a guest whose server is not known to reach v1.2 and saves nothing for it.
@MainActor
@Suite
struct RoomSettingsVersionGateTests {
    /// The room.
    nonisolated static let room = try! RoomId("!lobby:example.org")
    /// The settings the room has.
    nonisolated static let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .allowed)
    /// The same settings with only the name changed.
    nonisolated static let renamed = RoomSettings(name: "Ideas", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .allowed)
    /// The same settings with every field a guest could reach for changed.
    nonisolated static let everything = RoomSettings(name: "Ideas", topic: "Daily", joinRule: .knock, history: .joined, encrypted: true, guests: .allowed)

    /// The capabilities of a guest on a server advertising `versions`.
    static func guest(_ versions: [String]) -> AccountCapabilities {
        AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: versions)))
    }

    /// A guest on v1.1 is not offered changes: saving a draft that changes the name, topic, join rule, history and
    /// encryption, or only the name, leaves the form as it was (no encryption question either) and asks the editor
    /// nothing.
    @Test func aGuestOnVersionOnePointOneSavesNoSetting() {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, capabilities: LiveCapabilities(Self.guest(["v1.1"])), time: ManualTimeSource().timeSource)

        // Act
        let availability = model.changeAvailability
        model.save(Self.everything)
        let afterEverything = model.state
        model.save(Self.renamed)
        let afterRename = model.state

        // Assert
        #expect(availability == .needsFullAccount)
        #expect(afterEverything == .editing(Self.current))
        #expect(afterRename == .editing(Self.current))
        #expect(gateways.asked.isEmpty)
    }

    /// The same form offers changes once the guest's server is known to reach v1.2, without being built again: saving the
    /// new name starts at once and ends with the name applied.
    @Test func aGuestsFormOffersChangesOnceItsServerReachesVersionOnePointTwo() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let capabilities = LiveCapabilities(Self.guest(["v1.1"]))
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, capabilities: capabilities, time: ManualTimeSource().timeSource)

        // Act
        capabilities.update(Self.guest(["v1.1", "v1.2"]))
        let availability = model.changeAvailability
        model.save(Self.renamed)
        let started = model.state
        let saved = started == .saving(done: [], remaining: 1) ? await awaitState(of: model) { if case .saved = $0 { true } else { false } } : started

        // Assert
        #expect(availability == .offered)
        #expect(started == .saving(done: [], remaining: 1))
        #expect(saved == .saved([RoomSettingResult(change: .name("Ideas"), outcome: .applied)]))
    }

    /// A guest whose server stops being known to reach v1.2 while the encryption question is open changes nothing when
    /// it confirms: the form shows the settings as they are.
    @Test func aConfirmationAfterTheCapabilityIsLostChangesNothing() {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let capabilities = LiveCapabilities(Self.guest(["v1.2"]))
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, capabilities: capabilities, time: ManualTimeSource().timeSource)
        model.save(Self.everything)
        let asking = model.state

        // Act
        capabilities.update(Self.guest(["v1.1"]))
        model.confirmEncryption()

        // Assert
        #expect(asking == .confirmingEncryption(Self.everything))
        #expect(model.state == .editing(Self.current))
        #expect(gateways.asked.isEmpty)
    }

    /// A member is offered changes whatever its server advertises, and a guest whose server's versions are not known
    /// is not.
    @Test func aMemberIsAlwaysOfferedChangesAndAGuestWithUnknownVersionsIsNot() {
        // Arrange
        let member = RoomSettingsModel(
            room: Self.room, settings: Self.current, editor: ScriptedRoomGateways(),
            capabilities: LiveCapabilities(AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.1"])))), time: ManualTimeSource().timeSource)
        let unknown = RoomSettingsModel(
            room: Self.room, settings: Self.current, editor: ScriptedRoomGateways(),
            capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))), time: ManualTimeSource().timeSource)

        // Act
        let offered = [member.changeAvailability, unknown.changeAvailability]

        // Assert
        #expect(offered == [.offered, .needsFullAccount])
    }
}
