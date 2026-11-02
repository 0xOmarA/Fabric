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

/// Rooms in spaces through the app's production composition against tuwunel (W12.2, W14.10; the A29 repairs R139 and
/// R058; `spaces.md` "Managing rooms/spaces included in a space"): Add to Space writes the space's `m.space.child` and
/// the room's canonical `m.space.parent`, each `via` the account's own server; Remove from Space empties both; and New
/// Room inside a space names the space as its parent and makes the space list it, each read back from the server's own
/// state as the account's user.
///
/// Every backend is the one `AccountSurface` hands the window (`admin.spacePlacement`, `forms.creator`). Nothing waits
/// on a clock: an edit is followed to the arrival of a new event at its state key, whatever it carries.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct SpacePlacementCapabilityTests {
    /// The account's server as a `via` lists it.
    static func ownVia(_ scenario: AppSurfaceScenario) -> JSONValue {
        [.string(scenario.user.userID.server.rawValue)]
    }

    /// R139, R058: placing Plans in Team writes Team's `m.space.child` for Plans with `via` the account's server, and
    /// Plans' `m.space.parent` for Team with the same `via`, canonical, since Plans names no other canonical parent.
    @Test func placingARoomInASpaceWritesChildAndParent() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-spaces-place"), user: "alice") { scenario in
            // Arrange
            let space = try await RoomAdminSteps.roomHeld(RoomAccessCapabilityTests.space(named: "Team"), in: scenario)
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans"], in: scenario)

            // Act
            let outcome = await scenario.surface.admin.spacePlacement.place(room, in: space)
            if case .queued = outcome {
                try await RoomAdminSteps.untilArrived("m.space.child", stateKey: room.rawValue, of: space, after: nil, in: scenario)
                try await RoomAdminSteps.untilArrived("m.space.parent", stateKey: space.rawValue, of: room, after: nil, in: scenario)
            }
            let child = try await RoomAdminSteps.serverState("m.space.child", stateKey: room.rawValue, of: space, readBy: scenario.user, in: scenario)
            let parent = try await RoomAdminSteps.serverState("m.space.parent", stateKey: space.rawValue, of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(outcome == .queued(.written(.canonical)))
            #expect(child?["via"] == Self.ownVia(scenario))
            #expect(parent?["via"] == Self.ownVia(scenario))
            #expect(parent?["canonical"] == true)
        }
    }

    /// R139: taking Plans out of Team, which the server shows linked both ways, writes `{}` to Team's child event for
    /// Plans and to Plans' parent event for Team. Plans names Team as its canonical parent from its creation, the link
    /// the backend reads from the store; Team's child event, which it does not read, is put on the server afterwards.
    @Test func removingARoomFromASpaceClearsBoth() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-spaces-remove"), user: "alice") { scenario in
            // Arrange
            let space = try await RoomAdminSteps.roomHeld(RoomAccessCapabilityTests.space(named: "Team"), in: scenario)
            let via = Self.ownVia(scenario)
            let parentLink: JSONValue = ["type": "m.space.parent", "state_key": .string(space.rawValue), "content": ["via": via, "canonical": true]]
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans", "initial_state": [parentLink]], in: scenario)
            try await RoomAdminSteps.putState("m.space.child", stateKey: room.rawValue, of: space, content: ["via": via], as: scenario.user, in: scenario)
            try await RoomAdminSteps.untilArrived("m.space.child", stateKey: room.rawValue, of: space, after: nil, in: scenario)
            let childBefore = try await RoomAdminSteps.newestEvent("m.space.child", stateKey: room.rawValue, of: space, in: scenario)
            let parentBefore = try await RoomAdminSteps.newestEvent("m.space.parent", stateKey: space.rawValue, of: room, in: scenario)

            // Act
            let outcome = await scenario.surface.admin.spacePlacement.remove(room, from: space)
            if case .queued = outcome {
                try await RoomAdminSteps.untilArrived("m.space.child", stateKey: room.rawValue, of: space, after: childBefore, in: scenario)
                try await RoomAdminSteps.untilArrived("m.space.parent", stateKey: space.rawValue, of: room, after: parentBefore, in: scenario)
            }
            let child = try await RoomAdminSteps.serverState("m.space.child", stateKey: room.rawValue, of: space, readBy: scenario.user, in: scenario)
            let parent = try await RoomAdminSteps.serverState("m.space.parent", stateKey: space.rawValue, of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(outcome == .queued(.removed))
            #expect(child == JSONObject())
            #expect(parent == JSONObject())
        }
    }

    /// R058, CR-W12-98: New Room inside Team creates Plans naming Team as its canonical parent, and the creation then
    /// makes Team list Plans as a child, each `via` the account's server.
    @Test func createRoomInASpaceMakesItAChild() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-spaces-create-in"), user: "alice") { scenario in
            // Arrange
            let space = try await RoomAdminSteps.roomHeld(RoomAccessCapabilityTests.space(named: "Team"), in: scenario)

            // Act
            let outcome = await scenario.surface.forms.creator.create(RoomAccessCapabilityTests.plans(place: .inSpace(space)))
            let room = RoomAccessCapabilityTests.created(outcome)
            var child: JSONObject?
            var parent: JSONObject?
            if let room {
                try await RoomAdminSteps.untilArrived("m.space.child", stateKey: room.rawValue, of: space, after: nil, in: scenario)
                child = try await RoomAdminSteps.serverState("m.space.child", stateKey: room.rawValue, of: space, readBy: scenario.user, in: scenario)
                parent = try await RoomAdminSteps.serverState("m.space.parent", stateKey: space.rawValue, of: room, readBy: scenario.user, in: scenario)
            }

            // Assert
            #expect(room != nil)
            #expect(child?["via"] == Self.ownVia(scenario))
            #expect(parent?["via"] == Self.ownVia(scenario))
            #expect(parent?["canonical"] == true)
        }
    }
}
