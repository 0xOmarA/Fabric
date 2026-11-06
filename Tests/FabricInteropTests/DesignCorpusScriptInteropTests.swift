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
/// tenant and to a design world, and both must answer with the same shape (status, error code and the answer's member
/// names, a server's own reverse-domain members aside), so a scripted answer that drifts from the server's fails here
/// and nowhere else. Each request is the one Fabric sends (the reset probe carries a placeholder new password). Facts
/// never hold IDs, tokens or values, only shapes.
struct DesignCorpusScriptInteropTests {
    /// Discovery, the login flows, a password login, the signed-out reset probe and the background reads of a
    /// signed-in client answer with tuwunel's shapes.
    @Test func designCorpusScriptsMatchTuwunel() async throws {
        // Arrange
        let tuwunel = try await TuwunelRuleServer.make(guests: false)
        let real = try await tuwunel.user("design")
        let world = DesignScriptWorld()
        let scripted = try world.register("design", password: "design-password")

        // Act
        let fromTuwunel = try await Self.shapes(user: real.userId, password: real.password) { method, path, body, signedIn in
            let answer = try await tuwunel.tenant.request(
                RawAdminRequest(method: TuwunelRuleServer.harnessMethod(method), path: path, query: [:], body: body),
                as: signedIn ? try TuwunelRuleServer.testAccount(real) : nil)
            return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
        }
        let fromWorld = try await Self.shapes(user: scripted.userId.rawValue, password: "design-password") { method, path, body, signedIn in
            await world.call(method, path, body: body, as: signedIn ? scripted : nil)
        }

        // Assert
        #expect(fromWorld == fromTuwunel)
        #expect(fromTuwunel.count == Self.requestCount)
    }

    /// The number of requests `shapes` sends.
    static let requestCount = 14

    /// The shape of each answer to the corpus's scripted requests, sent through `send` as `user` (signed in with
    /// `password`) where a request needs an account.
    static func shapes(
        user: String, password: String, _ send: (FabricAPI.HTTPMethod, String, JSONValue?, Bool) async throws -> RuleAnswer
    ) async throws -> [String] {
        let client = "/_matrix/client/"
        let me = RulePath.segment(user)
        let requests: [(String, FabricAPI.HTTPMethod, String, JSONValue?, Bool)] = [
            ("well-known", .get, "/.well-known/matrix/client", nil, false),
            ("versions", .get, client + "versions", nil, false),
            ("auth metadata", .get, client + "v1/auth_metadata", nil, false),
            ("login flows", .get, client + "v3/login", nil, false),
            (
                "password login", .post, client + "v3/login",
                ["type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user)], "password": .string(password)], false
            ),
            ("reset probe", .post, client + "v3/account/password", ["new_password": "probe-placeholder"], false),
            ("capabilities", .get, client + "v3/capabilities", nil, true),
            ("media config", .get, client + "v1/media/config", nil, true),
            ("key backup", .get, client + "v3/room_keys/version", nil, true),
            ("turn", .get, client + "v3/voip/turnServer", nil, true),
            ("filter", .post, client + "v3/user/\(me)/filter", ["room": ["timeline": ["limit": 10]]], true),
            ("push rules", .get, client + "v3/pushrules/", nil, true),
            ("presence", .put, client + "v3/presence/\(me)/status", ["presence": "online"], true),
            ("profile", .get, client + "v3/profile/\(me)", nil, true),
        ]
        var shapes: [String] = []
        for (name, method, path, body, signedIn) in requests {
            let answer = try await send(method, path, body, signedIn)
            let members = answer.json.objectMembers?.map(\.key.rawValue).filter { !Self.isVendorMember($0) }.sorted().joined(separator: ",") ?? "-"
            shapes.append("\(name): \(answer.outcome) {\(members)}")
        }
        return shapes
    }
}

extension DesignCorpusScriptInteropTests {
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
    func call(_ method: FabricAPI.HTTPMethod, _ path: String, body: JSONValue?, as account: ModelAccount?) async -> RuleAnswer {
        let request = ServerRequest(
            method, path, body: body.map { .bytes($0.encoded()) } ?? .empty, caller: account.map { .bearer($0.accessToken) } ?? .anonymous)
        guard case .answered(let answer) = await server.exchange(request) else {
            return RuleAnswer(status: 0, json: .null)
        }
        return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
    }
}
