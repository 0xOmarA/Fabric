package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricWork

/// What a server offers to be a room's policy server (`policy_servers.md`): the key its judgements are signed with.
package struct PolicyServerOffer: Sendable, Equatable {
    /// The server that would judge the room's events.
    package let server: ServerName
    /// The Ed25519 key its judgements are signed with, as the server published it.
    package let ed25519Key: String

    /// An offer from its parts.
    package init(server: ServerName, ed25519Key: String) {
        self.server = server
        self.ed25519Key = ed25519Key
    }
}

/// Finding a room's policy server and designating it (`policy_server.yaml`, `policy_servers.md`).
///
/// Clients never talk to a policy server; they only need its name and key to set `m.room.policy`. The lookup asks
/// the name the user typed for its `/.well-known/matrix/policy_server`; the state event is then an ordinary state
/// command on the room's lane.
///
/// ```swift
/// let offer = try await PolicyServerDiscovery.lookup(server, sender: coordinator)
/// let command = try PolicyServerDiscovery.designation(of: offer, in: room)
/// ```
package enum PolicyServerDiscovery {
    /// The offer `server` publishes, asked of its hostname without the port (`policy_server.yaml`: "the hostname of
    /// the Policy Server's server name", `https://hostname/.well-known/matrix/policy_server`); a server without one
    /// answers 404, which is the server's `M_NOT_FOUND`.
    package static func lookup(_ server: ServerName, sender: any RequestSender, trace: TraceID = .random()) async throws(NetworkFailure) -> PolicyServerOffer {
        let homeserver: HomeserverURL
        do {
            homeserver = try HomeserverURL(validating: "https://\(server.hostname)")
        } catch {
            throw .localFault(.unbuildableRequest(.invalidURL))
        }
        let options = ReadOptions(base: SendOptions(dependency: .remoteServer(server), whenOffline: .failImmediately, trace: trace))
        let response = try await sender.read(GetWellknownPolicy(), scope: .anonymous(homeserver), options: options).value
        return PolicyServerOffer(server: server, ed25519Key: response.publicKeys.ed25519)
    }

    /// The state command that designates `offer`'s server as the policy server of `room`.
    package static func designation(of offer: PolicyServerOffer, in room: RoomId) throws(IdentifierError) -> SetStateCommand {
        let keys = JSONObject(members: [JSONObject.Member(key: "ed25519", value: .string(offer.ed25519Key))])
        let content = JSONObject(members: [
            JSONObject.Member(key: "via", value: .string(offer.server.rawValue)), JSONObject.Member(key: "public_keys", value: .object(keys)),
        ])
        return SetStateCommand(room: room, eventType: try EventType("m.room.policy"), stateKey: StateKey(""), content: content)
    }
}
