import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Join All in the space browser against tuwunel through the app's production composition (the lead's decision on the
/// third audit's SB1): the question is asked before anything reaches the server, and Join joins exactly the rooms it
/// named. Alice owns a public space of three public rooms and one room that takes a request; Bob browses it with the
/// backend `AccountSurface.admin.spaces(access:)` hands the window. Alice, the second person, reads Bob's member event
/// in each room from the server: none while the question is asked, `join` in the three rooms afterwards, and nothing in
/// the room that takes a request; the proxy's log is what the server was sent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpaceJoinAllIntegrationTests {
    @Test func joinAllAsksBeforeTheServerSeesAJoinAndJoinsOnlyTheListedRooms() async throws {
        try await AppSurfaceScenario.with(user: "bob") { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await PublishedRooms.create(
                ["name": "Engineering", "preset": "public_chat", "creation_content": ["type": "m.space"]], by: alice, in: scenario)
            var rooms: [RoomId] = []
            for name in ["Builds", "Design", "Releases"] {
                rooms.append(try await PublishedRooms.create(["name": .string(name), "preset": "public_chat"], by: alice, in: scenario))
            }
            let door = try await PublishedRooms.create(
                [
                    "name": "Door", "preset": "private_chat", "room_version": "10",
                    "initial_state": [["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]]],
                ], by: alice, in: scenario)
            let via: JSONValue = [.string(alice.userID.server.rawValue)]
            for child in rooms + [door] {
                try await RoomAdminSteps.putState("m.space.child", stateKey: child.rawValue, of: space, content: ["via": via], as: alice, in: scenario)
            }
            let model = SpaceExplorerModel(space: space, browser: scenario.surface.admin.spaces(access: .member), time: scenario.time.timeSource)
            model.load()
            await model.settled()
            let mark = try await scenario.proxy.logMark()

            // Act
            model.joinAll()
            await model.settled()
            let activity = model.state.activity
            let sentWhileAsked = try await PublishedRooms.membershipRequests(since: mark, in: scenario)
            var seenWhileAsked: [String] = []
            for room in rooms {
                seenWhileAsked.append(try await PublishedRooms.memberEvent(of: scenario.user.userID, in: room, readBy: alice, in: scenario).membership)
            }
            model.confirmJoinAll()
            await model.settled()
            let facts = RoomFacts(account: scenario.user.userID)
            let joined = rooms
            try await UpgradeSteps.untilStored(scenario, "Bob in the three rooms") { snapshot throws(StoreFailure) in
                for room in joined {
                    guard case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) else {
                        return nil
                    }
                }
                return true
            }
            var seenAfter: [String] = []
            for room in rooms + [door] {
                seenAfter.append(try await PublishedRooms.memberEvent(of: scenario.user.userID, in: room, readBy: alice, in: scenario).membership)
            }
            let sent = try await PublishedRooms.membershipRequests(since: mark, in: scenario)

            // Assert
            guard case .asking(let question) = activity else {
                Issue.record("Join All did not ask: \(activity)")
                return
            }
            #expect(Set(question.rooms.map(\.id)) == Set(rooms))
            #expect(question.rooms.compactMap { $0.name?.revealForDisplay() }.sorted() == ["Builds", "Design", "Releases"])
            #expect(question.asking.map(\.id) == [door])
            #expect(sentWhileAsked.isEmpty)
            #expect(seenWhileAsked == ["none", "none", "none"])
            #expect(seenAfter == ["join", "join", "join", "none"])
            #expect(sent == ["join", "join", "join"])
        }
    }
}
