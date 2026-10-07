package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricWork

/// Guest sign-in (`guest_access.md`): a guest is an account the server creates without credentials, which can read
/// world-readable rooms and join rooms whose `m.room.guest_access` is `can_join`.
///
/// A server that does not allow guests refuses with `M_FORBIDDEN`, which the caller shows as "this server does not
/// offer guest access". The request runs before any account store exists, so like login it goes out under the
/// anonymous scope of the homeserver and is not an intent; the answer carries the guest's token, which the sign-in
/// path stores the way it stores any other session.
///
/// ```swift
/// let guest = try await GuestRegistration.register(on: homeserver, deviceName: "Fabric (guest)", sender: coordinator)
/// ```
package enum GuestRegistration {
    /// Registers a guest on `homeserver` with a first device named `deviceName`.
    package static func register(on homeserver: HomeserverURL, deviceName: String?, sender: any RequestSender, trace: TraceID = .random())
        async throws(NetworkFailure) -> RegisterResponse
    {
        try await sender.send(
            Register(kind: .guest, request: RegisterRequest(initialDeviceDisplayName: deviceName)), scope: .anonymous(homeserver),
            options: SendOptions(whenOffline: .failImmediately, trace: trace)
        ).value
    }
}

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
    /// The offer `server` publishes; a server without one answers 404, which is the server's `M_NOT_FOUND`.
    package static func lookup(_ server: ServerName, sender: any RequestSender, trace: TraceID = .random()) async throws(NetworkFailure) -> PolicyServerOffer {
        let homeserver: HomeserverURL
        do {
            homeserver = try HomeserverURL(validating: "https://\(server.rawValue)")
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
