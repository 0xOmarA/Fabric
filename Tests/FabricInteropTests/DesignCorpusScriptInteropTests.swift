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
/// server's fails here and nowhere else. Each request is the one Fabric sends (the signed-out reset carries a placeholder
/// new password; the preview asks for what the corpus previews nothing of on the tenant). The directory search names one
/// room published on both sides (public, with a name, a topic and an alias, as rows 14, 18 and 22 list theirs), so the
/// chunk entry the corpus scripts is compared with tuwunel's `PublishedRoomsChunk`, the values Ask to Join and the
/// directory read (join rule, world readable, guests, member count) included. The push-rule writes Fabric's Hide Alerts
/// makes (row 7) are made on both sides and read back; the media the corpus's people upload (rows 1, 2, 4, 6, 8, 9 and
/// 11) is uploaded to the tenant and hosted on the world, and both are read back: the original, under a file name, a
/// thumbnail, a file that is no image and an ID neither holds. The tags API rows 10 and 19 use, which the design world
/// answers through the model's own routes (`TagRoutes.swift`, asked before the scripted ones), is written, read, deleted
/// and read again on the published room.
///
/// A shape is the status, the error code and every member name at every depth (a server's own reverse-domain members
/// aside), with the values Fabric's gates read (owner decision 15): the spec versions `/versions` lists and the
/// unstable features Fabric reads there, the login flows' types, every capability's values (the room versions
/// included) and the upload limit. Shapes never hold IDs, tokens or other values. The registration flows are the
/// model's `POST /register`, which `FakeServerModelInteropTests` checks.
struct DesignCorpusScriptInteropTests {
    /// The spec reads row 21's checks compare with find what they read and fail on what they cannot: the single sign-on
    /// flow's and provider's `required` lists, the provider's properties and the server metadata's `required` list are
    /// non-empty and hold what the checks name, while a member no list holds and a marker no file has fail the read,
    /// so a spec file that moves or renames its list can never leave a check comparing with nothing.
    @Test func specSchemaReadsFailWhenTheirListIsMissing() throws {
        // Arrange
        let spec = SpecSchemas()

        // Act
        let flow = try spec.required(in: "definitions/sso_login_flow.yaml", containing: "type")
        let provider = try spec.required(in: "definitions/sso_login_flow.yaml", containing: "id")
        let properties = try spec.properties(in: "definitions/sso_login_flow.yaml", after: "title: IdP")
        let metadata = try spec.required(in: "oauth_server_metadata.yaml", containing: "issuer")
        let missingMember = #expect(throws: SpecSchemaFailure.self) { try spec.required(in: "definitions/sso_login_flow.yaml", containing: "no-such-member") }
        let missingMarker = #expect(throws: SpecSchemaFailure.self) { try spec.properties(in: "definitions/sso_login_flow.yaml", after: "title: NoSuchSchema") }

        // Assert
        #expect(flow.contains("type") && provider.contains("id") && provider.contains("name"), "\(flow) \(provider)")
        #expect(properties.isSuperset(of: ["id", "name", "icon", "brand"]), "\(properties)")
        #expect(metadata.contains("issuer") && metadata.count > 1, "\(metadata)")
        #expect(missingMember == .noRequiredList(file: "definitions/sso_login_flow.yaml", member: "no-such-member"))
        #expect(missingMarker == .noProperties(file: "definitions/sso_login_flow.yaml", marker: "title: NoSuchSchema"))
    }

    /// Discovery, the login flows, a password login, a signed-out password reset and the background reads of a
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
        let publishedRoom = try #require(published.json.field("room_id")?.textValue, "\(published)")
        let owner = try await tuwunel.user("design-owner")
        let closed = try await tuwunel.call(.post, "createRoom", body: ["name": "Closed Room", "preset": "private_chat"], as: owner)
        let closedRoom = try #require(closed.json.field("room_id")?.textValue, "\(closed)")

        world.routes.publish(
            DirectoryEntry(
                room: try RoomId("!climbing:fabric.test"), name: "Climbing Club \(term)", topic: "Saturdays at the crag", alias: "#\(term):fabric.test",
                joinedMembers: 1, joinRule: "public", worldReadable: false, guestCanJoin: false))

        // Act
        let fromTuwunel = try await Self.shapes(user: real.userId, password: real.password, directoryTerm: term, room: publishedRoom) { request in
            let answer = try await tuwunel.tenant.request(
                RawAdminRequest(method: TuwunelRuleServer.harnessMethod(request.method), path: request.path, query: request.query, body: request.body),
                as: request.signedIn ? try TuwunelRuleServer.testAccount(real) : nil)
            return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
        }
        let fromWorld = try await Self.shapes(user: scripted.userId.rawValue, password: "design-password", directoryTerm: term, room: "!climbing:fabric.test") { request in
            await world.call(request, as: request.signedIn ? scripted : nil)
        }

        let image = CorpusFileBytes.png(width: 64, height: 48) { pixel in
            pixel.x < 32 ? CorpusColour(red: 51, green: 115, blue: 217) : CorpusColour(red: 242, green: 153, blue: 38)
        }
        let pdf = CorpusFileBytes.pdf([CorpusRectangle(x: 72, y: 680, width: 468, height: 40, colour: CorpusColour(red: 51, green: 115, blue: 217))])
        let tuwunelFederation = try await Self.federationShapes(refusedRoom: closedRoom) { request in
            let answer = try await tuwunel.tenant.request(
                RawAdminRequest(method: TuwunelRuleServer.harnessMethod(request.method), path: request.path, query: request.query, body: request.body),
                as: try TuwunelRuleServer.testAccount(real))
            return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
        }
        for standing in Self.federationAnswers(refusedRoom: "!closed:fabric.test") {
            world.server.answerAlways(standing.pattern, with: .response(standing.answer))
        }
        let worldFederation = try await Self.federationShapes(refusedRoom: "!closed:fabric.test") { request in
            await world.call(request, as: scripted)
        }
        let tuwunelMedia = try await Self.mediaShapes(
            image: try await Self.upload(image, type: "image/png", name: "photo.png", to: tuwunel, as: real),
            pdf: try await Self.upload(pdf, type: "application/pdf", name: "notes.pdf", to: tuwunel, as: real)
        ) { path, query in
            let answer = try await tuwunel.tenant.request(
                RawAdminRequest(method: .get, path: path, query: query), as: try TuwunelRuleServer.testAccount(real))
            return MediaAnswer(status: answer.status, headers: answer.headers, body: [UInt8](answer.body))
        }
        let worldMedia = try await Self.mediaShapes(
            image: world.routes.media.host(image, contentType: "image/png", fileName: "photo.png"),
            pdf: world.routes.media.host(pdf, contentType: "application/pdf", fileName: "notes.pdf")
        ) { path, query in
            await world.media(path, query: query, as: scripted)
        }

        let signInProblems = try await Self.signInSpecProblems(of: DesignScriptWorld(), icon: world.routes.media.hostIcon(image, contentType: "image/png", fileName: "github.png"))

        // Assert
        #expect(signInProblems.isEmpty, "\(signInProblems)")
        #expect(fromWorld == fromTuwunel)
        #expect(fromTuwunel.count == Self.requestCount)
        #expect(worldFederation == tuwunelFederation)
        #expect(worldMedia == tuwunelMedia)
        #expect(tuwunelMedia.count == Self.mediaRequestCount)
        let directory = try #require(fromTuwunel.first { $0.hasPrefix("directory:") })
        #expect(directory.contains("join_rule=public") && directory.contains("num_joined_members=1"), "\(directory)")
    }

    /// The number of requests `shapes` sends.
    static let requestCount = 31

    /// The members whose scalar values are part of the shape: what Fabric's gates read to decide what to offer.
    static let gatedValues: Set<String> = [
        "capabilities", "flows", "m.upload.size", "unstable_features", "join_rule", "world_readable", "guest_can_join", "num_joined_members",
        "enabled", "default", "rule_id", "actions", "valid", "available",
    ]
    /// The members whose lists of strings are part of the shape: the spec versions.
    static let gatedLists: Set<String> = ["versions"]
    /// The unstable features Fabric reads from `/versions` (MSC3266's room summary).
    static let readFeatures: Set<String> = [RoomSummaryRoute.unstableFeature.rawValue]

    /// The shape of each answer to the corpus's scripted requests, sent through `send` as `user` (signed in with
    /// `password`) where a request needs an account; the directory search asks for `directoryTerm`, which names the one
    /// room each side published, and the tags requests (rows 10 and 19) tag that room, `room`.
    static func shapes(
        user: String, password: String, directoryTerm: String, room: String, _ send: (ScriptedRequest) async throws -> RuleAnswer
    ) async throws -> [String] {
        let client = "/_matrix/client/"
        let me = RulePath.segment(user)
        let tags = client + "v3/user/\(me)/rooms/\(RulePath.segment(room))/tags"
        let order = JSONValue.number(try JSONNumber("0.5"))
        let requests = [
            ScriptedRequest("well-known", .get, "/.well-known/matrix/client"),
            ScriptedRequest("versions", .get, client + "versions"),
            ScriptedRequest("auth metadata", .get, client + "v1/auth_metadata"),
            ScriptedRequest("login flows", .get, client + "v3/login"),
            ScriptedRequest(
                "password login", .post, client + "v3/login",
                body: ["type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user)], "password": .string(password)]),
            ScriptedRequest(
                "signed-out reset", .post, client + "v3/account/password", body: ["new_password": "reset-placeholder", "logout_devices": true]),
            ScriptedRequest("username free", .get, client + "v3/register/available", query: ["username": "free-\(directoryTerm)"]),
            ScriptedRequest("token validity", .get, client + "v1/register/m.login.registration_token/validity", query: ["token": "not-a-registration-token"]),
            ScriptedRequest("username taken", .get, client + "v3/register/available", query: ["username": String(user.dropFirst().prefix { $0 != ":" })]),
            ScriptedRequest("capabilities", .get, client + "v3/capabilities", signedIn: true),
            ScriptedRequest("media config", .get, client + "v1/media/config", signedIn: true),
            ScriptedRequest("key backup", .get, client + "v3/room_keys/version", signedIn: true),
            ScriptedRequest("turn", .get, client + "v3/voip/turnServer", signedIn: true),
            ScriptedRequest("filter", .post, client + "v3/user/\(me)/filter", body: ["room": ["timeline": ["limit": 10]]], signedIn: true),
            ScriptedRequest("push rules", .get, client + "v3/pushrules/", signedIn: true),
            ScriptedRequest(
                "push rule added", .put, client + "v3/pushrules/global/override/design-mute",
                body: ["conditions": [["kind": "event_match", "key": "room_id", "pattern": "!design:example.org"]], "actions": []], signedIn: true),
            ScriptedRequest("push rule read", .get, client + "v3/pushrules/global/override/design-mute", signedIn: true),
            ScriptedRequest("push rule disabled", .put, client + "v3/pushrules/global/override/design-mute/enabled", body: ["enabled": false], signedIn: true),
            ScriptedRequest("push rule enabled read", .get, client + "v3/pushrules/global/override/design-mute/enabled", signedIn: true),
            ScriptedRequest("push rule actions read", .get, client + "v3/pushrules/global/override/design-mute/actions", signedIn: true),
            ScriptedRequest("push rule deleted", .delete, client + "v3/pushrules/global/override/design-mute", signedIn: true),
            ScriptedRequest("push rule gone", .get, client + "v3/pushrules/global/override/design-mute", signedIn: true),
            ScriptedRequest("push rule room added", .put, client + "v3/pushrules/global/room/!design:example.org", body: ["actions": []], signedIn: true),
            ScriptedRequest("presence", .put, client + "v3/presence/\(me)/status", body: ["presence": "online"], signedIn: true),
            ScriptedRequest("profile", .get, client + "v3/profile/\(me)", signedIn: true),
            ScriptedRequest(
                "directory", .post, client + "v3/publicRooms", body: ["limit": 20, "filter": ["generic_search_term": .string(directoryTerm)]],
                signedIn: true),
            ScriptedRequest(
                "link preview", .get, client + "v1/media/preview_url", query: ["url": "https://example.invalid/nothing"], signedIn: true),
            ScriptedRequest("tag added", .put, tags + "/u.Projects", body: ["order": order], signedIn: true),
            ScriptedRequest("tags read", .get, tags, signedIn: true),
            ScriptedRequest("tag deleted", .delete, tags + "/u.Projects", signedIn: true),
            ScriptedRequest("tags gone", .get, tags, signedIn: true),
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
    /// The server row 18 cannot reach.
    static let remoteServer = "example.net"
    /// The alias of row 18's remote room.
    static let remoteAlias = "#remote:example.net"

    /// Row 18's standing answers as the corpus installs them: the unreachable server for the remote alias, its join and
    /// the remote directory, and the ACL refusal for a join of `refusedRoom`.
    static func federationAnswers(refusedRoom: String) -> [StandingAnswer] {
        let client = "/_matrix/client/v3/"
        return [
            StandingAnswer(RequestPattern(.get, client + "directory/room/" + RulePath.segment(remoteAlias)), DesignRoutes.unreachableAlias),
            StandingAnswer(RequestPattern(.post, client + "join/" + RulePath.segment(remoteAlias)), DesignRoutes.unreachableJoin),
            StandingAnswer(RequestPattern(.post, client + "publicRooms"), DesignRoutes.unreachableDirectory),
            StandingAnswer(RequestPattern(.get, client + "publicRooms"), DesignRoutes.unreachableDirectory),
            StandingAnswer(RequestPattern(.post, client + "join/" + RulePath.segment(refusedRoom)), DesignRoutes.aclRefusal),
        ]
    }

    /// The shape of each answer to row 18's requests through `send`: a join of `example.net`'s alias, its directory (a
    /// search and a listing) and the alias's resolution, which need a server neither side can reach, and a join of `refusedRoom`, which refuses it
    /// (an invite-only room on tuwunel; the world's scripted ACL refusal, `federationAnswers`).
    static func federationShapes(refusedRoom: String, _ send: (ScriptedRequest) async throws -> RuleAnswer) async throws -> [String] {
        let client = "/_matrix/client/v3/"
        let requests = [
            ScriptedRequest("remote alias", .get, client + "directory/room/\(RulePath.segment(remoteAlias))", signedIn: true),
            ScriptedRequest("remote join", .post, client + "join/\(RulePath.segment(remoteAlias))", body: [:], signedIn: true),
            ScriptedRequest("remote directory", .post, client + "publicRooms", query: ["server": remoteServer], body: ["limit": 20], signedIn: true),
            ScriptedRequest("remote directory list", .get, client + "publicRooms", query: ["server": remoteServer, "limit": "30"], signedIn: true),
            ScriptedRequest("refused join", .post, client + "join/\(RulePath.segment(refusedRoom))", body: [:], signedIn: true),
        ]
        var shapes: [String] = []
        for request in requests {
            let answer = try await send(request)
            shapes.append("\(request.name): \(answer.outcome) \(shape(of: answer.json, gated: false, top: true))")
        }
        return shapes
    }

    /// The number of requests `mediaShapes` sends.
    static let mediaRequestCount = 6

    /// The shape of each answer to the media reads Fabric sends for `image` and `pdf` (`mxc://` URIs of the same bytes
    /// on each side), through `send`: the status and error code, the content type, the disposition's kind and file name,
    /// and whether an original's bytes are the uploaded ones.
    static func mediaShapes(image: String, pdf: String, _ send: (String, [String: String]) async throws -> MediaAnswer) async throws -> [String] {
        let media = "/_matrix/client/v1/media/"
        let imagePath = String(image.dropFirst("mxc://".count))
        let pdfPath = String(pdf.dropFirst("mxc://".count))
        let server = imagePath.prefix { $0 != "/" }
        let requests: [(name: String, path: String, query: [String: String])] = [
            ("image", media + "download/" + imagePath, [:]),
            ("image named", media + "download/" + imagePath + "/renamed.png", [:]),
            ("image thumbnail", media + "thumbnail/" + imagePath, ["width": "96", "height": "96", "method": "crop"]),
            ("pdf", media + "download/" + pdfPath, [:]),
            ("pdf thumbnail", media + "thumbnail/" + pdfPath, ["width": "96", "height": "96", "method": "scale"]),
            ("missing", media + "download/\(server)/neverUploadedHere", [:]),
        ]
        var shapes: [String] = []
        for request in requests {
            let answer = try await send(request.path, request.query)
            shapes.append("\(request.name): \(answer.shape)")
        }
        return shapes
    }

    /// Uploads `bytes` of `type` as `name` to the tenant as `account`; the URI.
    static func upload(_ bytes: [UInt8], type: String, name: String, to tuwunel: TuwunelRuleServer, as account: RuleAccount) async throws -> String {
        let answer = try await tuwunel.tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/media/v3/upload", query: ["filename": name], upload: RawAdminRequest.Upload(data: Data(bytes), contentType: type)),
            as: try TuwunelRuleServer.testAccount(account))
        let parsed = try JSONDocument.parse(answer.body).root.value()
        return try #require(parsed.field("content_uri")?.textValue, "\(answer.status) \(answer.text)")
    }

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

extension DesignCorpusScriptInteropTests {
    /// Row 21's single sign-on and OAuth answers, which tuwunel serves no counterpart of (no identity provider and no
    /// authorisation server on a tenant), checked against the spec in `.tools/matrix-spec` (CR-W14-61): the `m.login.sso`
    /// flow and its providers against `sso_login_flow.yaml`'s required members and properties, the server metadata
    /// against `oauth_server_metadata.yaml`'s required members, the client registration's answer against the spec's
    /// "Client registration" (201, the `client_id` and every registered value), and the token endpoint's answer against
    /// the members of the spec's sample response. The problems; empty when every answer matches.
    static func signInSpecProblems(of world: DesignScriptWorld, icon: String) async throws -> [String] {
        let spec = SpecSchemas()
        var problems: [String] = []
        world.routes.offer(.singleSignOn([DesignIdentityProvider(id: "oidc-github", name: "GitHub", brand: "github", icon: icon)]))
        let flows = await world.call(ScriptedRequest("login flows", .get, "/_matrix/client/v3/login"), as: nil).json.field("flows")?.arrayElements ?? []
        let sso = flows.first { $0.field("type")?.textValue == "m.login.sso" }
        let flowRequired = try spec.required(in: "definitions/sso_login_flow.yaml", containing: "type")
        let providerRequired = try spec.required(in: "definitions/sso_login_flow.yaml", containing: "id")
        let providerProperties = try spec.properties(in: "definitions/sso_login_flow.yaml", after: "title: IdP")
        problems += flowRequired.filter { sso?.field($0) == nil }.map { "sso flow lacks \($0)" }
        for provider in sso?.field("identity_providers")?.arrayElements ?? [] {
            let members = Set(provider.objectMembers?.map(\.key.rawValue) ?? [])
            problems += providerRequired.filter { !members.contains($0) }.map { "provider lacks \($0)" }
            problems += members.subtracting(providerProperties).sorted().map { "provider has \($0), which the schema does not list" }
        }
        if sso?.field("identity_providers")?.arrayElements?.isEmpty != false {
            problems.append("no provider listed")
        }
        world.routes.offer(.oauth)
        let metadata = await world.call(ScriptedRequest("auth metadata", .get, "/_matrix/client/v1/auth_metadata"), as: nil)
        problems += try spec.required(in: "oauth_server_metadata.yaml", containing: "issuer").filter { metadata.json.field($0) == nil }.map { "metadata lacks \($0)" }
        let registration: JSONValue = ["client_name": "Fabric", "redirect_uris": ["org.example.fabric:/oauth/callback"], "token_endpoint_auth_method": "none"]
        let registered = await world.call(ScriptedRequest("register", .post, "/oauth/register", body: registration), as: nil)
        if registered.status != 201 || registered.json.field("client_id")?.textValue == nil {
            problems.append("registration answered \(registered.status) \(registered.json)")
        }
        problems += (registration.objectMembers ?? []).filter { registered.json.field($0.key.rawValue) != $0.value }.map { "registration does not echo \($0.key.rawValue)" }
        let user = try UserId("@design:fabric.test")
        _ = try world.register("design", password: "design-password")
        guard let code = world.routes.authorize(user, scope: "urn:matrix:client:api:* urn:matrix:client:device:DESIGNDEV1") else {
            return problems + ["no code for a device scope"]
        }
        let token = await world.form(.post, "/oauth/token", ["grant_type": "authorization_code", "code": code, "redirect_uri": "org.example.fabric:/oauth/callback"])
        let sample: Set<String> = ["access_token", "token_type", "expires_in", "refresh_token", "scope"]
        let answered = Set(token.json.objectMembers?.map(\.key.rawValue) ?? [])
        if token.status != 200 || answered != sample || token.json.field("token_type")?.textValue != "Bearer" {
            problems.append("token answered \(token.status) with \(answered.sorted())")
        }
        let reused = await world.form(.post, "/oauth/token", ["grant_type": "authorization_code", "code": code])
        if reused.status != 400 {
            problems.append("a used code was exchanged again: \(reused.status)")
        }
        return problems
    }
}

/// The spec's OpenAPI files in `.tools/matrix-spec/data/api/client-server`, read as text: the `required` lists and the
/// property names the sign-in checks compare with, without a YAML parser. A list or property block that is not where
/// a check looks fails the read instead of answering empty, so a spec file that moves or renames it can never make a
/// check pass with nothing checked.
struct SpecSchemas {
    /// The folder of the client-server API's files.
    let folder: URL

    /// The spec beside this worktree.
    init() {
        folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools/matrix-spec/data/api/client-server", directoryHint: .isDirectory)
    }

    /// The lines of `file`.
    private func lines(of file: String) throws(SpecSchemaFailure) -> [Substring] {
        do {
            return try String(contentsOf: folder.appending(path: file), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        } catch {
            throw .unreadable(file)
        }
    }

    /// The first `required` list of `file` that holds `member`, written inline (`required: ['a', 'b']`) or as a block;
    /// it fails when no list holds `member`, since an empty list would check nothing.
    func required(in file: String, containing member: String) throws(SpecSchemaFailure) -> [String] {
        let lines = try lines(of: file)
        for (index, line) in lines.enumerated() where line.trimmingCharacters(in: .whitespaces).hasPrefix("required:") {
            let rest = line.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            let list: [String]
            if rest.contains("[") {
                list = rest.split(whereSeparator: { "[],' ".contains($0) }).map(String.init)
            } else {
                list = lines[(index + 1)...].prefix { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
                    .map { $0.trimmingCharacters(in: .whitespaces).dropFirst(2).trimmingCharacters(in: .whitespaces) }
            }
            if list.contains(member) {
                return list
            }
        }
        throw .noRequiredList(file: file, member: member)
    }

    /// The names of the properties of the first `properties:` after the line holding `marker`: the keys one level in;
    /// it fails when there are none, since an empty set would check nothing.
    func properties(in file: String, after marker: String) throws(SpecSchemaFailure) -> Set<String> {
        let lines = try lines(of: file)
        guard let start = lines.firstIndex(where: { $0.contains(marker) }),
            let header = lines[start...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "properties:" })
        else {
            throw .noProperties(file: file, marker: marker)
        }
        let depth = lines[header].prefix { $0 == " " }.count + 2
        var names: Set<String> = []
        for line in lines[(header + 1)...] {
            let indent = line.prefix { $0 == " " }.count
            if !line.trimmingCharacters(in: .whitespaces).isEmpty && indent < depth {
                break
            }
            if indent == depth, line.hasSuffix(":") {
                names.insert(line.trimmingCharacters(in: .whitespaces).dropLast().description)
            }
        }
        guard !names.isEmpty else {
            throw .noProperties(file: file, marker: marker)
        }
        return names
    }
}

/// Why the spec's schemas could not give a check what it compares with.
enum SpecSchemaFailure: Error, Equatable {
    /// The file could not be read.
    case unreadable(String)
    /// No `required` list of the file holds the member.
    case noRequiredList(file: String, member: String)
    /// No property is listed under the first `properties:` after the marker.
    case noProperties(file: String, marker: String)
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

    /// Reads the media at `path` with `query` as `account`.
    func media(_ path: String, query: [String: String], as account: ModelAccount) async -> MediaAnswer {
        let request = ServerRequest(
            .get, path, query: query.sorted { $0.key < $1.key }.map { QueryItem(name: $0.key, value: $0.value) }, body: .empty,
            caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await server.exchange(request) else {
            return MediaAnswer(status: 0, headers: [:], body: [])
        }
        let headers = Dictionary(answer.headers.fields.map { ($0.name.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        return MediaAnswer(status: answer.status, headers: headers, body: answer.body)
    }

    /// Sends one form-encoded `POST` to `path` with `members`.
    func form(_ method: FabricAPI.HTTPMethod, _ path: String, _ members: [String: String]) async -> RuleAnswer {
        let text = members.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
        let request = ServerRequest(method, path, body: .bytes(Array(text.joined(separator: "&").utf8)), caller: .anonymous)
        guard case .answered(let answer) = await server.exchange(request) else {
            return RuleAnswer(status: 0, json: .null)
        }
        return RuleAnswer(status: answer.status, json: (try? JSONDocument.parse(answer.body).root.value()) ?? .null)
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

/// One standing answer the corpus installs on a world: the requests it matches and what it answers them with.
struct StandingAnswer: Sendable {
    /// The requests it answers.
    let pattern: RequestPattern
    /// The answer.
    let answer: ServerResponse

    /// `answer` for every request `pattern` matches.
    init(_ pattern: RequestPattern, _ answer: ServerResponse) {
        self.pattern = pattern
        self.answer = answer
    }
}

/// A media answer: its status, headers and bytes.
struct MediaAnswer: Sendable {
    /// The status.
    let status: Int
    /// The headers, names lower-cased.
    let headers: [String: String]
    /// The body.
    let body: [UInt8]

    /// The status (with the error code of an error), the content type, the disposition's kind and file name, and the
    /// body's size class: a JSON error, or bytes.
    var shape: String {
        guard status == 200 else {
            let parsed = try? JSONDocument.parse(body).root.value()
            return "\(status) \(parsed?.field("errcode")?.textValue ?? "-")"
        }
        let type = headers["content-type"]?.split(separator: ";").first.map(String.init) ?? "-"
        let disposition = headers["content-disposition"] ?? "-"
        let kind = disposition.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "-"
        let name = disposition.firstRange(of: "filename=").map { disposition[$0.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) } ?? "-"
        return "200 type=\(type) disposition=\(kind) name=\(name)"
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
