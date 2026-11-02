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
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The directory's bridged networks through the app's production composition against tuwunel (W12.2; the A36 repair
/// R048; `third_party_networks.md`, `third_party_lookup.yaml`, `list_public_rooms.yaml` `third_party_instance_id`): with
/// a bridge registered (an application service YAML tuwunel loads, answered by FixtureHTTP), the backend the window gets
/// from `forms.bridgedNetworks` lists the bridge's protocol with its instance, and browsing that instance asks the
/// server's filtered directory for it.
///
/// The weaker oracle: tuwunel keeps no per-network room lists (it has no `PUT /directory/list/appservice/{networkId}/
/// {roomId}`) and answers a directory query scoped to an instance with its whole public directory, so what the scoped
/// page lists is tuwunel's directory, not the bridge's rooms. That the request names the instance in
/// `third_party_instance_id` is checked against the request body in `BridgedNetworksTests` (FabricPresentationTests); here the
/// proxy's log shows the filtered `POST /publicRooms` the scope needs, where an unscoped listing is a `GET`.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct BridgedNetworksCapabilityTests {
    /// The bridge's `irc` protocol: the specification's example fields and one instance.
    static let metadata = ##"""
        {"user_fields":["network","nickname"],"location_fields":["network","channel"],"icon":"mxc://example.org/aBcDeFgH",\##
        "field_types":{"network":{"regexp":"([a-z0-9]+\\.)*[a-z0-9]+","placeholder":"irc.example.org"},\##
        "nickname":{"regexp":"[^\\s#]+","placeholder":"username"},"channel":{"regexp":"#[^\\s]+","placeholder":"#foobar"}},\##
        "instances":[{"desc":"Example IRC","icon":"mxc://example.org/JkLmNoPq","fields":{"network":"irc.example.org"},\##
        "network_id":"example","instance_id":"irc-example"}]}
        """##

    /// Serves the bridge's protocol with FixtureHTTP, runs the scenario on a server whose registration names it as the
    /// bridge of `irc`, and stops the bridge afterwards, also when `body` throws.
    static func withBridge(suite: String, _ body: @MainActor (AppSurfaceScenario) async throws -> Void) async throws {
        let folder = try TestScratch.newFolder(named: "bridge")
        let file = folder.appending(path: "_matrix/app/v1/thirdparty/protocol/irc", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(metadata.utf8).write(to: file)
        let bridge = try await FixtureHTTP.serve(folder)
        do {
            let registration = AppserviceRegistration(id: "fixture", url: try bridge.baseURL, protocols: ["irc"])
            try await AppSurfaceScenario.with(InstanceVariant(suite: suite, appservice: .registered(registration)), user: "alice", body)
        } catch {
            await bridge.stop()
            throw error
        }
        await bridge.stop()
    }

    /// The first page of `instance`'s rooms through `model`, nil when there is no instance (the test then fails on the
    /// instances it found).
    static func firstPage(of instance: BridgedInstance?, in model: BridgedNetworksModel) async throws -> PublicRoomsPage? {
        guard let instance else {
            return nil
        }
        return try await model.rooms(of: instance, search: nil, since: nil)
    }

    /// R048: the bridged networks list `irc` with its one instance as the bridge describes it, and browsing that
    /// instance answers the server's filtered directory, which lists the room Bob published.
    @Test func bridgedNetworksListTheInstanceAndBrowseItsRooms() async throws {
        try await Self.withBridge(suite: "ag-bridged-networks") { scenario in
            // Arrange
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let room = try await PublishedRooms.create(["preset": "public_chat", "visibility": "public", "name": "Bridged Hall"], by: bob, in: scenario)
            let capabilities = AccountCapabilities(access: .member, versions: scenario.surface.serverFacts.values.versions)
            guard case .available(let model) = scenario.surface.forms.bridgedNetworks(for: capabilities) else {
                Issue.record("a member is not offered the bridged networks")
                return
            }

            // Act
            let networks = try await model.networks()
            let mark = try await scenario.proxy.logMark()
            let page = try await Self.firstPage(of: networks.first?.instances.first, in: model)
            let listings = try await scenario.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/publicRooms" }.map(\.method)

            // Assert
            #expect(networks.map(\.id) == ["irc"])
            #expect(
                networks.first?.instances == [
                    BridgedInstance(id: "irc-example", network: "example", description: "Example IRC", icon: "mxc://example.org/JkLmNoPq")
                ])
            #expect(listings == ["POST"])
            #expect(page?.rooms.map(\.id).contains(room) == true)
        }
    }
}
