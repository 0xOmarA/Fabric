import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room addresses and the directory listing through the app's production composition against tuwunel (W12.2, W14.10;
/// the A30 repairs R041 and R056; `_index.md` "Room aliases", `m.room.canonical_alias.yaml`, `directory.yaml`,
/// `list_public_rooms.yaml`): an address published through Room Settings resolves to the room and can become its main
/// address beside an alternative one, the room is listed in the directory and taken out again, and removing the main
/// address also clears it from `m.room.canonical_alias`, each read back from the server as the account's user.
///
/// Every backend is the one `AccountSurface` hands the window (`admin.roomSettings`). Nothing waits on a clock: each
/// change is followed by Room Settings' own follower until the server took or refused it, and one that queued nothing
/// ends the wait at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomAddressCapabilityTests {
    /// The alias `#local:<the account's server>`, its localpart made the tenant's own (`ScenarioServer.name`), since
    /// aliases are global on the shared server.
    static func alias(_ local: String, in scenario: AppSurfaceScenario) throws -> RoomAlias {
        try RoomAlias("#\(scenario.server.name(local)):\(scenario.user.userID.server.rawValue)")
    }

    /// The server's answer to resolving `alias` (`GET /directory/room/{roomAlias}`), as the scenario's user.
    static func resolution(of alias: RoomAlias, in scenario: AppSurfaceScenario) async throws -> ServerRead {
        try await RoomAdminSteps.serverRead("/_matrix/client/v3/directory/room/\(PublishedRooms.encoded(alias.rawValue))", readBy: scenario.user, in: scenario)
    }

    /// R041, R056: publishing #plans and #plans-team, then making #plans the main address and #plans-team an
    /// alternative, leaves #plans resolving to the room and `m.room.canonical_alias` naming #plans with #plans-team as
    /// its one `alt_aliases` entry.
    @Test func publishAliasThenMakeItTheMainAddressReadsBack() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans"], in: scenario)
            let main = try Self.alias("plans", in: scenario)
            let alternative = try Self.alias("plans-team", in: scenario)
            let settings = scenario.surface.admin.roomSettings

            // Act
            let publishedMain = await RoomAdminSteps.end(of: await settings.publish(main, in: room), in: scenario)
            let publishedAlternative = await RoomAdminSteps.end(of: await settings.publish(alternative, in: room), in: scenario)
            let madeMain = await RoomAdminSteps.end(of: await settings.editAddresses(.setMain(main), in: room), in: scenario)
            let addedAlternative = await RoomAdminSteps.end(of: await settings.editAddresses(.addAlternative(alternative), in: room), in: scenario)
            let resolved = try await Self.resolution(of: main, in: scenario)
            let canonical = try await RoomAdminSteps.serverState("m.room.canonical_alias", of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect([publishedMain, publishedAlternative, madeMain, addedAlternative] == Array(repeating: .accepted, count: 4))
            #expect(resolved.content?["room_id"] == .string(room.rawValue))
            #expect(canonical?["alias"] == .string(main.rawValue))
            #expect(canonical?["alt_aliases"] == [.string(alternative.rawValue)])
        }
    }

    /// R041: listing the room in the directory makes the server answer `public` for it, and taking it out `private`.
    @Test func listRoomInDirectoryThenUnlistReadsBack() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans"], in: scenario)
            let path = "/_matrix/client/v3/directory/list/room/\(PublishedRooms.encoded(room.rawValue))"
            let settings = scenario.surface.admin.roomSettings

            // Act
            let listed = await RoomAdminSteps.end(of: await settings.setDirectoryVisibility(.listed, of: room), in: scenario)
            let whileListed = try await RoomAdminSteps.serverRead(path, readBy: scenario.user, in: scenario)
            let unlisted = await RoomAdminSteps.end(of: await settings.setDirectoryVisibility(.unlisted, of: room), in: scenario)
            let afterUnlisting = try await RoomAdminSteps.serverRead(path, readBy: scenario.user, in: scenario)

            // Assert
            #expect(listed == .accepted)
            #expect(whileListed.content?["visibility"] == "public")
            #expect(unlisted == .accepted)
            #expect(afterUnlisting.content?["visibility"] == "private")
        }
    }

    /// R056: removing #plans, the room's main address, deletes it from the directory and clears it from
    /// `m.room.canonical_alias` (the edit Room Settings queues before the removal and follows with it), so the room no
    /// longer names an address that resolves nowhere. The room is created with the address (`room_alias_name`), which
    /// the server publishes and names as the main address in the room's initial state, where the backend reads it.
    ///
    /// The weaker oracle: tuwunel 1.9.3 itself drops a deleted alias from `m.room.canonical_alias` (without Fabric's
    /// clearing the read-back shows no main address either), so the read-back alone cannot fail without the clearing.
    /// The proxy's log shows Fabric's clearing at work: its edit reads the event first, and writes it unless tuwunel's
    /// own clearing, from the removal that runs beside it on another lane, already emptied it.
    @Test func removingTheMainAddressClearsTheCanonicalAlias() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans", "room_alias_name": .string(scenario.server.name("plans"))], in: scenario)
            let main = try Self.alias("plans", in: scenario)
            let user = scenario.user.userID
            try await UpgradeSteps.untilStored(scenario, "the main address") { snapshot throws(StoreFailure) in
                guard case .known(let addresses) = try RoomAddresses.read(of: room, for: user, in: snapshot), addresses.main == main else {
                    return nil
                }
                return true
            }

            let mark = try await scenario.proxy.logMark()

            // Act
            let removed = await RoomAdminSteps.end(of: await scenario.surface.admin.roomSettings.removeAlias(main, from: room), in: scenario)
            let canonical = try await RoomAdminSteps.serverState("m.room.canonical_alias", of: room, readBy: scenario.user, in: scenario)
            let resolved = try await Self.resolution(of: main, in: scenario)
            let clearing = try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/state/m.room.canonical_alias/") }.map(\.method)

            // Assert
            #expect(removed == .accepted)
            #expect(clearing.first == "GET")
            #expect(canonical != nil)
            #expect(canonical?["alias"] == nil)
            #expect(resolved.status == 404)
        }
    }
}
