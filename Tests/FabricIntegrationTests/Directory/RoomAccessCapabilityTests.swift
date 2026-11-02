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

/// Join rules and New Room through the app's production composition against tuwunel (W12.1, W12.2; the A28 repairs
/// R052 and R023, owner decision 3; `_index.md` "Join rules", `spaces.md`, `create_room.yaml`, `rooms/v12.md`): Room
/// Settings writes a restricted rule with its space in `allow`, and New Room creates a room opened to a space's members,
/// a space whose members cannot post, and a version 12 room with a co-creator, each read back from the server's own
/// state as the account's user.
///
/// Every backend is the one `AccountSurface` hands the window (`forms.settings`, `forms.creator`), never one the test
/// builds. Nothing waits on a clock: a creation answers once its intent names the room, which the server made before it
/// answered; a Room Settings write is followed to the sync echo of a new event at its state key, whatever it carries.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct RoomAccessCapabilityTests {
    /// The `createRoom` body of a space named `name`.
    static func space(named name: String) -> JSONValue {
        ["preset": "private_chat", "name": .string(name), "creation_content": ["type": "m.space"]]
    }

    /// The membership condition of `space` as an `allow` list names it, its members in key order as the server writes
    /// them (`RoomAdminSteps.sorted`).
    static func allowing(_ space: RoomId) -> JSONValue {
        RoomAdminSteps.sorted([["type": "m.room_membership", "room_id": .string(space.rawValue)]])
    }

    /// New Room's spec of a private, unencrypted room named "Plans", joined, placed and co-created as given.
    static func plans(joining: CreationJoining = .byVisibility, place: CreationPlace = .standalone, coCreators: [UserId] = []) -> CreateRoomSpec {
        CreateRoomSpec(
            name: "Plans", topic: nil, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: false,
            joining: joining, place: place, coCreators: coCreators)
    }

    /// The room a creation outcome names, nil for any other outcome (the test then reads nothing back and fails on the
    /// outcome).
    static func created(_ outcome: RoomCreationOutcome) -> RoomId? {
        guard case .created(let room) = outcome else {
            return nil
        }
        return room
    }

    /// The server's state of the room `outcome` created at `type`, read as the scenario's user; nil when nothing was
    /// created or the server holds no such event.
    static func createdState(_ type: String, of outcome: RoomCreationOutcome, in scenario: AppSurfaceScenario) async throws -> JSONObject? {
        guard let room = created(outcome) else {
            return nil
        }
        return try await RoomAdminSteps.serverState(type, of: room, readBy: scenario.user, in: scenario)
    }

    /// R052: in a version 10 room, Room Settings' join rule set to "members of Team" lands on the server as `restricted`
    /// with the space as the one `m.room_membership` condition of `allow`.
    @Test func roomSettingsSetRestrictedToASpaceAndReadItBack() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-access-restricted"), user: "alice") { scenario in
            // Arrange
            let space = try await RoomAdminSteps.roomHeld(Self.space(named: "Team"), in: scenario)
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "room_version": "10", "name": "Plans"], in: scenario)
            let before = try await RoomAdminSteps.storedEvent("m.room.join_rules", of: room, in: scenario)

            // Act
            let outcome = await scenario.surface.forms.settings.apply(.joinRule(.restricted([space])), in: room)
            if outcome == .applied {
                try await RoomAdminSteps.untilReplaced("m.room.join_rules", of: room, previous: before, in: scenario)
            }
            let rule = try await RoomAdminSteps.serverState("m.room.join_rules", of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(outcome == .applied)
            #expect(rule?["join_rule"] == "restricted")
            #expect(rule?["allow"].map(RoomAdminSteps.sorted) == Self.allowing(space))
        }
    }

    /// R052: New Room's "members of Team" creates the room with the `restricted` rule naming the space in its initial
    /// state, in a version the server lists with the rule (its default here).
    @Test func createRoomRestrictedToASpaceWritesTheAllowRule() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-access-create-restricted"), user: "alice") { scenario in
            // Arrange
            let space = try await RoomAdminSteps.roomHeld(Self.space(named: "Team"), in: scenario)
            _ = try await RoomAdminSteps.untilServerFacts(in: scenario, RoomAdminSteps.capabilitiesRead)

            // Act
            let outcome = await scenario.surface.forms.creator.create(Self.plans(joining: .spaceMembers(space)))
            let rule = try await Self.createdState("m.room.join_rules", of: outcome, in: scenario)

            // Assert
            #expect(Self.created(outcome) != nil)
            #expect(rule?["join_rule"] == "restricted")
            #expect(rule?["allow"].map(RoomAdminSteps.sorted) == Self.allowing(space))
        }
    }

    /// R023: a space made through New Room is a space on the server (`m.room.create` `type` `m.space`) whose members
    /// cannot post (`events_default` 100 in its power levels, `spaces.md`).
    @Test func createSpaceReadsBackTheSpaceTypeAndAPostingLevelOfAHundred() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-access-create-space"), user: "alice") { scenario in
            // Arrange
            let spec = CreateRoomSpec(
                name: "Team", topic: nil, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: true)

            // Act
            let outcome = await scenario.surface.forms.creator.create(spec)
            let create = try await Self.createdState("m.room.create", of: outcome, in: scenario)
            let levels = try await Self.createdState("m.room.power_levels", of: outcome, in: scenario)

            // Assert
            #expect(Self.created(outcome) != nil)
            #expect(create?["type"] == "m.space")
            #expect(levels?["events_default"] == 100)
        }
    }

    /// Owner decision 3: New Room with Bob as a co-creator creates a version 12 room, the newest stable version tuwunel
    /// lists with `additional_creators`, whose `m.room.create` names Bob there.
    @Test func createRoomWithACoCreatorReadsBackAdditionalCreators() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-access-create-cocreator"), user: "alice") { scenario in
            // Arrange
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            _ = try await RoomAdminSteps.untilServerFacts(in: scenario, RoomAdminSteps.capabilitiesRead)

            // Act
            let outcome = await scenario.surface.forms.creator.create(Self.plans(coCreators: [bob.userID]))
            let create = try await Self.createdState("m.room.create", of: outcome, in: scenario)

            // Assert
            #expect(Self.created(outcome) != nil)
            #expect(create?["room_version"] == "12")
            #expect(create?["additional_creators"] == [.string(bob.userID.rawValue)])
        }
    }
}
