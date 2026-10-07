import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The operations Fabric implements as typed endpoints only, against a server that does not serve them
/// (`old_sync.yaml`, `appservice_ping.yaml`, `appservice_room_directory.yaml`, `policy_server.yaml`): the request is
/// built and sent, and the refusal comes back as a typed error, never as a decoded value or a crash. tuwunel cannot
/// judge the successful answers of these, so those are judged by the specification's own examples (the weaker
/// oracle: `everySpecExampleRequestAndResponseRoundTrips` of FabricAPI).
@Suite(.scratchDirectory)
struct TypedEndpointIntegrationTests {
    /// tuwunel answers the deprecated global `initialSync` and `/events/{id}` with 404 `M_UNRECOGNIZED`, `/events`
    /// without a room with 400 `M_BAD_JSON`, an appservice ping with a user's token with 401 `M_UNAUTHORIZED`, and the
    /// appservice room-directory listing and the policy-server document with 404 `M_UNRECOGNIZED`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func typedOnlyEndpointsAreRefusedAsTypedErrors() async throws {
        try await DirectoryScenario.with(suite: "w122-typed-only") { scenario in
            // Arrange
            let key = try AccountKey("00112233445566778899aabbccddeeff")
            let sender = try AccountSender(instance: scenario.instance, account: scenario.alice)
            let room = try await scenario.createPublicRoom(name: "Typed")
            let event = try await scenario.say("hello", in: room, as: scenario.alice)
            let options = SendOptions(trace: .random())
            let readOptions = ReadOptions(base: options)

            // Act
            let initialSync = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.read(InitialSync(limit: 5), scope: .account(key), options: readOptions)
            }
            let oneEvent = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.read(GetOneEvent(eventId: event), scope: .account(key), options: readOptions)
            }
            let events = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.read(GetEvents(from: nil, serverTimeout: .seconds(1)), scope: .account(key), options: readOptions)
            }
            let ping = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.send(PingAppservice(appserviceId: "bridge"), scope: .account(key), options: options)
            }
            let listing = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.send(
                    UpdateAppserviceRoomDirectoryVisibility(
                        networkId: "irc", roomId: room, request: UpdateAppserviceRoomDirectoryVisibilityRequest(visibility: .public)),
                    scope: .account(key), options: options)
            }
            let policy = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                _ = try await sender.read(GetWellknownPolicy(), scope: .account(key), options: readOptions)
            }

            // Assert
            #expect(initialSync == .rejected(.unrecognized, status: 404))
            #expect(oneEvent == .rejected(.unrecognized, status: 404))
            #expect(events == .rejected(.badJson, status: 400))
            #expect(ping == .rejected(.unauthorized, status: 401))
            #expect(listing == .rejected(.unrecognized, status: 404))
            #expect(policy == .rejected(.unrecognized, status: 404))
        }
    }
}
