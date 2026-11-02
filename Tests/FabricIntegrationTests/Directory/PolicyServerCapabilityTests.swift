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

/// Room Settings' policy server through the app's production composition against tuwunel (W12.2, W14.10; the A122 item,
/// owner decision 2; `policy_servers.md`, `policy_server.yaml`, `m.room.policy.yaml`): on a server advertising v1.18
/// an admin is offered the setting, Set… looks the server up and saves the offer it published as the room's
/// `m.room.policy`, and Remove empties the event, each read back from the server's own state as the account's user.
///
/// tuwunel advertises no v1.18, so the proxy appends it to every `/versions` answer from the app's first request. The
/// lookup asks `https://<server name>/.well-known/matrix/policy_server`, an address the proxy does not listen on: the
/// app's production URL loading system runs behind `RoutingTransport` (`ScenarioWire.serverNameThroughProxy`), which
/// sends the server name's origin to the proxy as DNS and TLS would, and the proxy answers the well-known itself, since
/// tuwunel serves none; the request still goes through the backend's own request coordinator. The policy server is
/// the account's own server, the only one with a user joined to the room, as `m.room.policy.yaml` requires. Nothing
/// waits on a clock: each write is followed by Room Settings' own follower until the server took or refused it.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct PolicyServerCapabilityTests {
    /// The Ed25519 key the policy server publishes.
    static let key = "kDwRqPaZcbIdNyv7ShHjvYfAdXjdt+LdE6Pgg3bHs08"

    /// The proxy's rules: v1.18 appended to `/versions`, and the policy server's well-known answered with `key`.
    static let rules = [
        ScenarioProxyRule(match: .exactPath("/_matrix/client/versions", method: .get), fault: .rewrite([.append(path: "versions", values: ["v1.18"])])),
        ScenarioProxyRule(
            match: .exactPath("/.well-known/matrix/policy_server", method: .get),
            fault: .replace(ReplacementResponse(status: 200, body: .json(["public_keys": ["ed25519": .string(key)]])), forward: .never)),
    ]

    /// Owner decision 2: the setting is offered changeable to the room's admin; the offer Set… looks up names the
    /// server and its published key, and saving it lands `m.room.policy` with that server as `via` and the key as
    /// `public_keys.ed25519`; Remove then empties the event.
    @Test func setPolicyServerThenRemoveItReadsBack() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-policy-server"), user: "alice", rules: Self.rules, wire: .serverNameThroughProxy) {
            scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans"], in: scenario)
            let facts = try await RoomAdminSteps.untilServerFacts(in: scenario) { values in
                guard case .known(let versions) = values.versions else {
                    return false
                }
                return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 18))
            }
            let capabilities = AccountCapabilities(access: .member, versions: facts.versions)
            let settings = scenario.surface.admin.roomSettings
            let server = scenario.user.userID.server
            let mark = try await scenario.proxy.logMark()

            // Act
            let setting = await settings.policyServer(of: room, capabilities: capabilities)
            let lookup = await settings.lookUpPolicyServer(server)
            var saved: CommandEnd?
            if case .success(let offer) = lookup {
                saved = await RoomAdminSteps.end(of: await settings.setPolicyServer(offer, in: room), in: scenario)
            }
            let named = try await RoomAdminSteps.serverState("m.room.policy", of: room, readBy: scenario.user, in: scenario)
            let removed = await RoomAdminSteps.end(of: await settings.removePolicyServer(in: room), in: scenario)
            let emptied = try await RoomAdminSteps.serverState("m.room.policy", of: room, readBy: scenario.user, in: scenario)
            let lookups = try await scenario.proxy.log(since: mark).filter { $0.path == "/.well-known/matrix/policy_server" }

            // Assert
            #expect(setting == .supported(PolicyServerState(current: .none, change: .changeable)))
            #expect(lookup == .success(PolicyServerOffer(server: server, ed25519Key: Self.key)))
            #expect(lookups.count == 1)
            #expect(saved == .accepted)
            #expect(named?["via"] == .string(server.rawValue))
            #expect(named?["public_keys"] == ["ed25519": .string(Self.key)])
            #expect(removed == .accepted)
            #expect(emptied == JSONObject())
        }
    }
}
