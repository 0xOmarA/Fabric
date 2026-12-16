import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The window's wiring of two room settings rules (W12.2; the A28 repairs R052 and R060): the Settings tab's
/// form offers the join rules of the room's own version, as `forms.joinRules` reads them, and an overlong `/topic` typed
/// in the composer is refused with the sentence that names the limit and records no topic change.
///
/// Each test drives the composed window (`OpenWindow`), so a rule the backend keeps but the window does not wire fails
/// here. Nothing waits on a clock: the test waits until the window's command returned, whatever it did, and reads what
/// the sheet, the prompts and the store show once afterwards, so a command that ends some other way fails at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomInfoAndTopicWiringTests {
    /// A room version whose join rules differ from `[invite, public, knock]`, and the rules it offers.
    struct VersionCase: Sendable, CustomTestStringConvertible {
        /// The `m.room.create` content of the room.
        let create: String
        /// The join rules the version offers, in the form's order.
        let offered: [JoinRuleKind]
        /// The case's name in the test report.
        let testDescription: String
    }

    /// Version 1 has no knocking; version 10 adds `restricted` and `knock_restricted`.
    nonisolated static let versions = [
        VersionCase(create: #"{"room_version":"1","creator":"@alice:fabric.test"}"#, offered: [.invite, .publicRoom], testDescription: "version 1"),
        VersionCase(
            create: #"{"room_version":"10"}"#, offered: [.invite, .publicRoom, .knock, .restricted, .knockRestricted], testDescription: "version 10"),
    ]

    /// The live Settings tab offers the rules for the room version, in display order.
    @Test(arguments: versions)
    func settingsOfferTheRoomsJoinRules(_ version: VersionCase) async throws {
        // Arrange
        let create = SceneState(type: "m.room.create", content: version.create)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [create, .roomAdmin]])

        // Act
        let sheet = try await open.roomDetails(.settings)
        let settings = sheet.settings as? RoomSettingsTabController
        await open.close()

        // Assert
        #expect(settings?.model.joinRules == version.offered)
    }

    /// R060: `/topic` with a topic one character over `RoomTopicLimit` makes the window say that a topic can have at most
    /// that many characters, and records no `m.room.topic` state write. It waits for the window's message itself before
    /// reading it (UNSTABLE 14:37: read right after the commands settled, it was once read before it was said).
    @Test func overlongSlashTopicInTheComposerSaysTheLimitAndRecordsNoTopic() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.openRoom(open.rooms[0])
        let topic = String(repeating: "t", count: RoomTopicLimit.maximum + 1)

        // Act
        await open.sendInComposer("/topic " + topic)
        await open.scene.prompts.informations(atLeast: 1)
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        let writes = try await open.recordedPayloads(of: SetStateKind.self).map(\.command.eventType.rawValue)
        await open.close()

        // Assert
        #expect(told == [RoomCopy.refusal(.topicTooLong(maximum: RoomTopicLimit.maximum))])
        #expect(!writes.contains("m.room.topic"))
    }
}

extension OpenWindow {
    /// The payloads of the account's intents of `kind` the store holds now, in the order they were created, read once:
    /// for a test that knows every command it could have recorded has been decided, so a missing one fails at once.
    func recordedPayloads<Kind: IntentKind>(of kind: Kind.Type) async throws -> [Kind.Payload] where Kind.Payload: Sendable {
        try await scene.read(account.key) { snapshot throws(StoreFailure) -> [Kind.Payload] in
            var payloads: [Kind.Payload] = []
            for bytes in try snapshot.query(IntentIDsOfKind.byKind, Parameters(Kind.id.rawValue)) {
                guard let intent = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: intent, as: kind, in: snapshot) else {
                    continue
                }
                payloads.append(payload)
            }
            return payloads
        }
    }
}
