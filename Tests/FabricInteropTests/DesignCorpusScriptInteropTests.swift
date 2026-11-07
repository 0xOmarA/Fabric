import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// The design corpus's scripted routes (`DesignRoutes`, DESIGN.md 5.2, W14.17), checked once against tuwunel: each
/// request a signing-in and signed-in Fabric sends that the corpus scripts beyond `ServerModel` goes to a ServerFarm
/// tenant and to a design world, and both must answer with the same shape, so a scripted answer that drifts from the
/// server's fails here and nowhere else. Each request is the one Fabric sends (the reset probe carries a placeholder
/// new password; the preview asks for what the corpus previews nothing of on the tenant). The directory search names one
/// room published on both sides (public, with a name, a topic and an alias, as rows 14, 18 and 22 list theirs), so the
/// chunk entry the corpus scripts is compared with tuwunel's `PublishedRoomsChunk`, the values Ask to Join and the
/// directory read (join rule, world readable, guests, member count) included.
///
/// A shape is the status, the error code and every member name at every depth (a server's own reverse-domain members
/// aside), with the values Fabric's gates read (owner decision 15): the spec versions `/versions` lists and the
/// unstable features Fabric reads there, the login flows' types, every capability's values (the room versions
/// included) and the upload limit. Shapes never hold IDs, tokens or other values. The registration flows are the
/// model's `POST /register`, which `FakeServerModelInteropTests` checks.
struct DesignCorpusScriptInteropTests {
    /// Discovery, the login flows, a password login, the signed-out reset probe and the background reads of a
    /// signed-in client answer with tuwunel's shapes.
    @Test func designCorpusScriptsMatchTuwunel() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)
        let real = try await tuwunel.user("design")
        let world = DesignScriptWorld()
        let scripted = try world.register("design", password: "design-password")
        let term = "climbing-\(UUID().uuidString.prefix(8).lowercased())"
        let published = try await tuwunel.call(
            .post, "createRoom",
            body: [
                "name": .string("Climbing Club \(term)"), "topic": "Saturdays at the crag", "preset": "public_chat", "visibility": "public",
                "room_alias_name": .string(term),
            ], as: real)
        _ = try #require(published.json.field("room_id")?.textValue, "\(published)")
        world.routes.publish(
            DirectoryEntry(
                room: try RoomId("!climbing:fabric.test"), name: "Climbing Club \(term)", topic: "Saturdays at the crag", alias: "#\(term):fabric.test",
                joinedMembers: 1, joinRule: "public", worldReadable: false, guestCanJoin: false))

        // Act
        let fromTuwunel = try await Self.shapes(user: real.userId, password: real.password, directoryTerm: term) { request in
            let answer = try await tuwunel.tenant.request(
                RawAdminRequest(method: TuwunelRuleServer.harnessMethod(request.method), path: request.path, query: request.query, body: request.body),
                as: request.signedIn ? try TuwunelRuleServer.testAccount(real) : nil)
            return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
        }
        let fromWorld = try await Self.shapes(user: scripted.userId.rawValue, password: "design-password", directoryTerm: term) { request in
            await world.call(request, as: request.signedIn ? scripted : nil)
        }

        // Assert
        #expect(fromWorld == fromTuwunel)
        #expect(fromTuwunel.count == Self.requestCount)
        let directory = try #require(fromTuwunel.first { $0.hasPrefix("directory:") })
        #expect(directory.contains("join_rule=public") && directory.contains("num_joined_members=1"), "\(directory)")
    }

    /// The number of requests `shapes` sends.
    static let requestCount = 16

    /// The members whose scalar values are part of the shape: what Fabric's gates read to decide what to offer.
    static let gatedValues: Set<String> = [
        "capabilities", "flows", "m.upload.size", "unstable_features", "join_rule", "world_readable", "guest_can_join", "num_joined_members",
    ]
    /// The members whose lists of strings are part of the shape: the spec versions.
    static let gatedLists: Set<String> = ["versions"]
    /// The unstable features Fabric reads from `/versions` (MSC3266's room summary).
    static let readFeatures: Set<String> = [RoomSummaryRoute.unstableFeature.rawValue]

    /// The shape of each answer to the corpus's scripted requests, sent through `send` as `user` (signed in with
    /// `password`) where a request needs an account; the directory search asks for `directoryTerm`, which names the one
    /// room each side published.
    static func shapes(
        user: String, password: String, directoryTerm: String, _ send: (ScriptedRequest) async throws -> RuleAnswer
    ) async throws -> [String] {
        let client = "/_matrix/client/"
        let me = RulePath.segment(user)
        let requests = [
            ScriptedRequest("well-known", .get, "/.well-known/matrix/client"),
            ScriptedRequest("versions", .get, client + "versions"),
            ScriptedRequest("auth metadata", .get, client + "v1/auth_metadata"),
            ScriptedRequest("login flows", .get, client + "v3/login"),
            ScriptedRequest(
                "password login", .post, client + "v3/login",
                body: ["type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user)], "password": .string(password)]),
            ScriptedRequest("reset probe", .post, client + "v3/account/password", body: ["new_password": "probe-placeholder"]),
            ScriptedRequest("capabilities", .get, client + "v3/capabilities", signedIn: true),
            ScriptedRequest("media config", .get, client + "v1/media/config", signedIn: true),
            ScriptedRequest("key backup", .get, client + "v3/room_keys/version", signedIn: true),
            ScriptedRequest("turn", .get, client + "v3/voip/turnServer", signedIn: true),
            ScriptedRequest("filter", .post, client + "v3/user/\(me)/filter", body: ["room": ["timeline": ["limit": 10]]], signedIn: true),
            ScriptedRequest("push rules", .get, client + "v3/pushrules/", signedIn: true),
            ScriptedRequest("presence", .put, client + "v3/presence/\(me)/status", body: ["presence": "online"], signedIn: true),
            ScriptedRequest("profile", .get, client + "v3/profile/\(me)", signedIn: true),
            ScriptedRequest(
                "directory", .post, client + "v3/publicRooms", body: ["limit": 20, "filter": ["generic_search_term": .string(directoryTerm)]],
                signedIn: true),
            ScriptedRequest(
                "link preview", .get, client + "v1/media/preview_url", query: ["url": "https://example.invalid/nothing"], signedIn: true),
        ]
        var shapes: [String] = []
        for request in requests {
            let answer = try await send(request)
            shapes.append("\(request.name): \(answer.outcome) \(Self.shape(of: answer.json, gated: false, top: true))")
        }
        return shapes
    }
}

extension DesignCorpusScriptInteropTests {
    /// The shape of `value`: an object's member names, sorted, each with its value's shape; a list of objects as the
    /// sorted set of its elements' shapes; a gated list of strings with its sorted values; a scalar under a gated
    /// member with its value, and otherwise nothing. `top` drops a server's own members from the answer's object, and
    /// under `unstable_features` only the features Fabric reads count.
    static func shape(of value: JSONValue, gated: Bool, top: Bool = false, member: String = "") -> String {
        switch value {
        case .object(let object):
            let members = object.members.filter { entry in
                let name = entry.key.rawValue
                if member == "unstable_features" {
                    return readFeatures.contains(name)
                }
                return !(top && isVendorMember(name))
            }
            let parts = members.map { entry in
                let name = entry.key.rawValue
                let inner = shape(of: entry.value, gated: gated || gatedValues.contains(name), member: name)
                return inner.isEmpty ? name : "\(name)\(inner)"
            }
            return "{" + parts.sorted().joined(separator: ",") + "}"
        case .array(let elements):
            if gatedLists.contains(member) {
                return "[" + elements.compactMap(\.textValue).sorted().joined(separator: ",") + "]"
            }
            return "[" + Set(elements.map { shape(of: $0, gated: gated) }).sorted().joined(separator: "|") + "]"
        case .string(let text): return gated ? "=\(text)" : ""
        case .bool(let flag): return gated ? "=\(flag)" : ""
        case .number(let number): return gated ? "=\(number.text)" : ""
        case .null: return gated ? "=null" : ""
        }
    }

    /// Whether a member name is a server's own (a reverse-domain name outside the spec's `m.` namespace, such as
    /// tuwunel's server-information member of `/versions`): no client reads it, so it is not part of an answer's shape.
    static func isVendorMember(_ name: String) -> Bool {
        name.contains(".") && !name.hasPrefix("m.")
    }
}

/// One design world as the corpus's scene has it: a `MemoryHomeserver` with `ServerModel`'s routes and the scripted
/// `DesignRoutes`, reached in plain client-API requests.
final class DesignScriptWorld: Sendable {
    /// The server.
    let server: MemoryHomeserver
    /// Its scripted routes.
    let routes: DesignRoutes

    /// A world called `fabric.test`.
    init() {
        server = MemoryHomeserver(time: ManualTimeSource())
        let model = ServerModel(server: server, serverName: "fabric.test")
        routes = DesignRoutes(server: server, model: model, serverName: "fabric.test")
    }

    /// Registers `localpart` with `password`.
    func register(_ localpart: String, password: String) throws -> ModelAccount {
        try routes.register(localpart, password: password, displayName: localpart)
    }

    /// Sends one request, as `account` when given.
    func call(_ scripted: ScriptedRequest, as account: ModelAccount?) async -> RuleAnswer {
        let request = ServerRequest(
            scripted.method, scripted.path, query: scripted.query.sorted { $0.key < $1.key }.map { QueryItem(name: $0.key, value: $0.value) },
            body: scripted.body.map { .bytes($0.encoded()) } ?? .empty, caller: account.map { .bearer($0.accessToken) } ?? .anonymous)
        guard case .answered(let answer) = await server.exchange(request) else {
            return RuleAnswer(status: 0, json: .null)
        }
        return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
    }
}

/// One request of the comparison: what it is called in the shapes, what it sends, and whether it needs an account.
struct ScriptedRequest: Sendable {
    /// The name in the shapes.
    let name: String
    /// The method.
    let method: FabricAPI.HTTPMethod
    /// The path.
    let path: String
    /// The query.
    let query: [String: String]
    /// The JSON body.
    let body: JSONValue?
    /// Whether the request is sent signed in.
    let signedIn: Bool

    /// A request from its parts.
    init(_ name: String, _ method: FabricAPI.HTTPMethod, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, signedIn: Bool = false) {
        self.name = name
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.signedIn = signedIn
    }
}
