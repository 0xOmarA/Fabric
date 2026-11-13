import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Location through the app as it ships (DESIGN.md C57): Alice shares a room with Bob, a nio client, and chooses Location
/// in the composer's Add menu. Positions come from a stand-in location source, never from macOS, so no test asks for
/// permission or reads a real device. Bob's nio reads what arrived.
///
/// Breakage (recorded 2026-11-13): without the window's location sender, the Add menu holds Photos… and Files… only, and
/// the first test stops at "the Add menu's Location".
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LocationCapabilityTests {
    /// What Alice is told when macOS does not let Fabric read her location.
    static let refusal = "Fabric can't use your location. Allow it in System Settings › Privacy & Security › Location Services."

    /// A fix of 51.5007, -0.1246 within 35 m: Bob's nio receives one `m.location` from Alice whose `geo_uri` carries the
    /// position and its uncertainty, and whose body names it.
    @Test func locationFromTheAddMenuReachesNioAsAGeoURI() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: FixedLocationSource.at(latitude: 51.5007, longitude: -0.1246, accuracy: 35))
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.chooseLocation()
            try await app.settle("Bob's nio received the location", untilAsync: {
                (try? await bob.locations(in: room).isEmpty) == false
            })

            // Assert
            let received = try await bob.locations(in: room)
            #expect(received.map(\.sender) == [alice.userID])
            #expect(received.map(\.geo) == ["geo:51.5007,-0.1246;u=35"])
            #expect(received.allSatisfy { $0.body.contains("51.5007") && $0.body.contains("-0.1246") })
            #expect(app.prompts.informations.isEmpty)
        }
    }

    /// Location is refused by macOS: nothing reaches Bob, and Alice is told how to allow it.
    @Test func refusedLocationSendsNothingAndSaysWhy() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Meet", members: [alice])
            let app = try await scenario.launchApp(location: FixedLocationSource(.refused(.denied)))
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.chooseLocation()
            try await app.settle("Alice told why") { app.prompts.informations == [Self.refusal] }

            // Assert
            let history = try await scenario.server.history(of: room, as: bob.account)
            #expect(try await bob.locations(in: room).isEmpty)
            #expect(!history.contains { $0.type == "m.room.message" && $0.sender == alice.userID })
        }
    }
}

/// A location message as nio received it.
struct ReceivedLocation: Equatable {
    /// Its sender.
    let sender: UserId
    /// Its `geo_uri`.
    let geo: String
    /// Its `body`.
    let body: String
}

extension CapabilityCounterpart {
    /// The `m.location` messages nio received in `room`, after a sync.
    func locations(in room: RoomId) async throws -> [ReceivedLocation] {
        try await nio.syncOnce()
        return nio.peer.events(named: "room_message").compactMap { event in
            guard (try? event.data.decode(String.self, at: "room_id")) == room.rawValue, let source = event.data["source"],
                let content = source["content"], (try? content.decode(String.self, at: "msgtype")) == "m.location"
            else {
                return nil
            }
            return try? ReceivedLocation(
                sender: source.decode(UserId.self, at: "sender"), geo: content.decode(String.self, at: "geo_uri"), body: content.decode(String.self, at: "body"))
        }
    }
}

extension CapabilityApp {
    /// Chooses Location in the shown room's composer's Add menu.
    func chooseLocation() async throws {
        let surface = try window.pane.composerSurface
        let menu = surface.addMenu()
        guard let index = menu.items.firstIndex(where: { $0.title == "Location" }) else {
            throw CapabilityFailure.noForm("the Add menu's Location (\(menu.items.map(\.title)))")
        }
        await act { menu.performActionForItem(at: index) }
    }
}
