import FabricAPI
import FabricAccount
import FabricCore
import FabricMedia
import FabricPresentation
import FabricSync
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// The room settings form sets and removes the room's photo in the same save as the other settings (R055, R184; DESIGN
/// 3.18's Change Name and Photo, ES 1.4.7): a chosen photo and a removal are one change each, they wait for the
/// encryption question with the rest of the draft, and a guest's photo is refused before the backend is asked while its
/// removal goes out. Every wait follows the model's own state changes.
@MainActor
struct RoomPhotoSettingsTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")
    /// The settings the form shows.
    nonisolated private static let current = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
    /// The photo the user chose.
    nonisolated private static let choice = RoomPhotoChoice(file: URL(filePath: "/Users/someone/Pictures/lobby.png"))

    /// Saving the shown settings with a chosen photo applies exactly one change, the photo, and ends with its result.
    @Test func savingOnlyAPhotoAppliesOnePhotoChange() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.save(Self.current, photo: .choose(Self.choice))
        let saved = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(saved == .saved([RoomSettingResult(change: .photo(Self.choice), outcome: .applied)]))
        #expect(gateways.asked == ["apply \(RoomSettingChange.photo(Self.choice))"])
    }

    /// Removing the photo (or choosing the monogram) applies one removal and nothing else.
    @Test func removingThePhotoAppliesOneRemoval() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.save(Self.current, photo: .remove)
        let saved = await awaitState(of: model) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(saved == .saved([RoomSettingResult(change: .removePhoto, outcome: .applied)]))
        #expect(gateways.asked == ["apply \(RoomSettingChange.removePhoto)"])
    }

    /// A guest on a server that lists the state write for guests may remove the photo but not set one (setting is an
    /// upload): the photo ends refused for a full account without reaching the backend, the name change and the
    /// removal go out.
    @Test func aGuestsPhotoIsRefusedBeforeTheBackendAndItsRemovalGoesOut() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.19"]))))
        let setting = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, capabilities: guest, time: ManualTimeSource().timeSource)
        let removing = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, capabilities: guest, time: ManualTimeSource().timeSource)
        let renamed = RoomSettings(name: "Ideas", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)

        // Act
        setting.save(renamed, photo: .choose(Self.choice))
        let refused = await awaitState(of: setting) { if case .saved = $0 { true } else { false } }
        removing.save(Self.current, photo: .remove)
        let removed = await awaitState(of: removing) { if case .saved = $0 { true } else { false } }

        // Assert
        #expect(
            refused
                == .saved([
                    RoomSettingResult(change: .name("Ideas"), outcome: .applied),
                    RoomSettingResult(change: .photo(Self.choice), outcome: .refused(.needsFullAccount(.setRoomPhoto))),
                ]))
        #expect(removed == .saved([RoomSettingResult(change: .removePhoto, outcome: .applied)]))
        #expect(gateways.asked == ["apply \(RoomSettingChange.name("Ideas"))", "apply \(RoomSettingChange.removePhoto)"])
    }

    /// A draft that switches encryption on keeps its photo while the form asks: confirming applies both, last the
    /// photo; declining forgets the photo, so the next save of the shown settings changes nothing.
    @Test func thePhotoWaitsForTheEncryptionQuestionWithTheDraft() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let confirming = RoomSettingsModel(room: Self.room, settings: Self.current, editor: gateways, time: ManualTimeSource().timeSource)
        let declining = RoomSettingsModel(room: Self.room, settings: Self.current, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let encrypted = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: true, guests: .notAllowed)

        // Act
        confirming.save(encrypted, photo: .choose(Self.choice))
        confirming.confirmEncryption()
        let confirmed = await awaitState(of: confirming) { if case .saved = $0 { true } else { false } }
        declining.save(encrypted, photo: .choose(Self.choice))
        declining.declineEncryption()
        declining.save(Self.current)
        let afterDecline = declining.state

        // Assert
        #expect(
            confirmed
                == .saved([
                    RoomSettingResult(change: .enableEncryption, outcome: .applied), RoomSettingResult(change: .photo(Self.choice), outcome: .applied),
                ]))
        #expect(afterDecline == .saved([]))
    }

    /// Each refusal of a photo change says why in its result line.
    @Test func refusedPhotoResultsSayWhy() throws {
        // Arrange
        let results = [
            RoomSettingResult(change: .photo(Self.choice), outcome: .refused(.photoNotPrepared(.preparation(.tooLarge(limit: 1_000))))),
            RoomSettingResult(change: .photo(Self.choice), outcome: .refused(.photoNotPrepared(.notAnImage))),
            RoomSettingResult(change: .removePhoto, outcome: .refused(.notPermitted(.belowLevel(RequiredLevel(source: .send(wireType: "m.room.avatar"), level: 50))))),
        ]

        // Act
        let lines = results.map(RoomCopy.result)

        // Assert
        #expect(lines[0].hasPrefix("Photo: This photo is larger than the server allows"))
        #expect(lines[1] == "Photo: Choose a photo or another image.")
        #expect(lines[2] == "Photo: You don't have permission to change this in this room.")
    }
}
