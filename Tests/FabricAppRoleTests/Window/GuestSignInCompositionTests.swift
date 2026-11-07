import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import FabricWork
import Foundation
import Testing

/// A guest is a stored account (owner decision 13; EI 1.36, 1.9): signed in through the production sign-in composition
/// of the app (`AppScene` over the in-process homeserver, its accounts, rooms and syncs a `ServerModel` whose strict
/// gate refuses any guest call outside the spec's list), stored with access `guest`, its typed name queued in the
/// creation transaction and sent by the guest's owner. Every wait is the scene's: it ends at an event or fails as soon
/// as the scene is at rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GuestSignInCompositionTests {
    /// After discovery the methods offer guest sign-in; `continueAsGuest(name: "Ada")` signs in and the window shows the
    /// account. Its registry row says access guest, stage active and replaces nothing; its credentials say guest and its
    /// gate is confirmed from local evidence; while the owner's profile write is held at the server the store holds
    /// exactly one queued `edge.profileEdit`, setting `displayname` to "Ada". The owner then sends `{"displayname":
    /// "Ada"}` once, its intent ends when the server answers, the strict gate refused nothing, and after a relaunch the
    /// account is owned again.
    @Test func guestSignInStoresAGuestWhoseTypedNameItsOwnerSendsAndIsOwnedAgainAfterARelaunch() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let model = try GuestSignInServer.model(on: scene.server, versions: ["v1.1", "v1.2", "v1.19"])
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(GuestSignInServer.name)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = signIn.model.state

        // Act
        signIn.model.continueAsGuest(name: "Ada")
        await scene.settle { composition.window?.session != nil || SignInCompositionTests.hasStopped(signIn.model.state) }
        let account = try #require(composition.window?.session?.surface.account, "\(signIn.model.state)")
        let write = GuestSignInServer.displayName(of: account.userId)
        await scene.settle { scene.server.count(matching: write) > 0 }
        let profile = scene.server.exchanges(matching: write).first?.request.body.json
        let readers = try #require(composition.window?.session?.surface.readers)
        let stored = try await GuestSignInStore.read(from: readers)
        _ = scene.server.answer(write, with: .ok([:]))
        await scene.settle(untilAsync: { (try? await GuestSignInStore.read(from: readers).nameEdits.isEmpty) == true })
        let sent = scene.server.exchanges(matching: write)
        let end = await scene.quit(composition, run: run)
        let relaunch = scene.composition()
        let rerun = scene.launch(relaunch)
        await scene.runUntilFirstFrame()
        await scene.settle(untilAsync: { await relaunch.process?.runtime.coordinator.runtime(of: account.key) != nil })
        let ownedAgain = await relaunch.process?.runtime.coordinator.runtime(of: account.key) != nil
        let secondEnd = await scene.quit(relaunch, run: rerun)

        // Assert
        guard case .choosing(let options, nil) = methods else {
            Issue.record("the methods are not shown: \(methods)")
            return
        }
        #expect(options.guest)
        #expect(account.access == .guest)
        #expect(account.stage == .active)
        #expect(account.replaces == .original)
        #expect(stored.tokenAccess == GuestSignInStore.guestAccess)
        #expect(stored.gateBasis == GuestSignInStore.localEvidence)
        #expect(stored.nameEdits == [ProfileEditOperation.set(field: "displayname", value: .string("Ada"))])
        #expect(profile.flatMap(GuestSignInServer.displayName(in:)) == "Ada")
        #expect(sent.count == 1)
        #expect(model.guestRequestsRefused == 0)
        #expect(ownedAgain)
        #expect(end == .quit)
        #expect(secondEnd == .quit)
    }
}

extension GuestSignInCompositionTests {
    /// Guest sign-in follows the server (owner decision 15; EI 1.36): `POST /register?kind=guest` is in the spec since
    /// v1.2, so where `/versions` advertises only v1.1 the methods after discovery offer no guest sign-in and
    /// `continueAsGuest(name: "Ada")` changes nothing. The sheet stays on the methods, no window shows an account, the
    /// registry stays empty, and the only registration request is the methods page's probe (`POST /register` without a
    /// `kind`): no `kind=guest` registration is sent.
    @Test func guestSignInIsNotOfferedWhereTheServerAdvertisesOnlyVersionOnePointOne() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try GuestSignInServer.model(on: scene.server, versions: ["v1.1"])
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(GuestSignInServer.name)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let methods = signIn.model.state

        // Act
        signIn.model.continueAsGuest(name: "Ada")
        let rest = await scene.settleEnding { false }
        let end = signIn.model.state
        let session = composition.window?.session
        let rows = try await composition.process?.registry.accounts()
        let registrations = GuestSignInServer.registrationKinds(on: scene.server)
        let quit = await scene.quit(composition, run: run)

        // Assert
        guard case .choosing(let options, nil) = methods else {
            Issue.record("the methods are not shown: \(methods)")
            return
        }
        #expect(!options.guest)
        #expect(rest == .resting)
        #expect(Self.isChoosing(end), "\(end)")
        #expect(session == nil)
        #expect(rows?.isEmpty == true)
        #expect(registrations == [GuestSignInServer.noKind])
        #expect(quit == .quit)
    }

    /// Whether the sheet shows the methods with no notice.
    private static func isChoosing(_ state: SignInState) -> Bool {
        if case .choosing(_, nil) = state {
            return true
        }
        return false
    }
}

/// The in-process server of the guest sign-in test: a `ServerModel` named `example.org` that registers guests, with
/// discovery answered as tuwunel without OAuth answers it, and the sign-in form's password-reset probe answered as a
/// server temporarily unable to (`503`), as the scene's held wire answers it.
enum GuestSignInServer {
    /// What the user types.
    static let name = "example.org"

    /// What `registrationKinds(on:)` records for a registration without a `kind`.
    static let noKind = "none"

    /// The model on `server`, its gate strict for a server advertising the newest of `versions`, and the discovery
    /// answers, `/versions` advertising `versions`.
    static func model(on server: MemoryHomeserver, versions: [String]) throws -> ServerModel {
        let model = ServerModel(server: server, serverName: name)
        let newest = versions.compactMap { SpecVersion($0) }.max() ?? SpecVersion(major: 1, minor: 0)
        model.setGuestGate(.strict(try GuestAccessJudge.oracle.get(), advertising: newest))
        let unrecognized = ServerOutcome.response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request"))
        server.answerAlways(RequestPattern(.get, "/.well-known/matrix/client"), with: unrecognized)
        server.answerAlways(RequestPattern(.get, "/_matrix/client/v1/auth_metadata"), with: unrecognized)
        server.answerAlways(RequestPattern(.get, "/_matrix/client/versions"), with: .response(.ok(["versions": .array(versions.map { .string($0) })])))
        server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/login"), with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        server.answerAlways(
            RequestPattern(.post, "/_matrix/client/v3/account/password"),
            with: .response(.matrixError(status: 503, errcode: "M_UNKNOWN", message: "Temporarily unavailable")))
        return model
    }

    /// The `kind` of every `POST /register` `server` received, in order, `noKind` for one without it.
    static func registrationKinds(on server: MemoryHomeserver) -> [String] {
        server.exchanges(matching: RequestPattern(.post, "/_matrix/client/v3/register")).map { exchange in
            exchange.request.query.first { $0.name == "kind" }?.value ?? noKind
        }
    }

    /// The guest's display-name write.
    static func displayName(of user: UserId) -> RequestPattern {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let segment = user.rawValue.addingPercentEncoding(withAllowedCharacters: unreserved) ?? user.rawValue
        return RequestPattern(.put, "/_matrix/client/v3/profile/\(segment)/displayname")
    }

    /// The `displayname` of a request body; nil when it has none.
    static func displayName(in body: ServerJSONBody) -> String? {
        guard case .parsed(let document) = body else {
            return nil
        }
        return try? document.root.decode(String.self, at: "displayname")
    }
}

/// What a new guest's store holds of its access, its gate and its queued name.
struct GuestSignInStore: Sendable {
    /// `credentials.access` of a guest.
    static let guestAccess: Int64 = 2
    /// `identity_binding.gate_basis` confirmed by local evidence.
    static let localEvidence: Int64 = 2

    /// `credentials.access`.
    let tokenAccess: Int64
    /// `identity_binding.gate_basis`.
    let gateBasis: Int64
    /// The queued `edge.profileEdit` intents' operations, oldest first.
    let nameEdits: [ProfileEditOperation]

    /// What the store `readers` read holds now.
    static func read(from readers: ReaderPool) async throws -> GuestSignInStore {
        try await readers.read { snapshot throws(StoreFailure) in
            var edits: [ProfileEditOperation] = []
            for raw in try snapshot.query(GuestProfileEditQuery.ids, NoBindings()) {
                guard let id = try? IntentID(bytes: raw),
                    case .found(let payload) = try IntentRecords.payload(of: id, as: AccountOperationKind<ProfileEditOperation>.self, in: snapshot)
                else {
                    continue
                }
                edits.append(payload.operation)
            }
            return GuestSignInStore(
                tokenAccess: try snapshot.query(GuestColumnQuery.tokenAccess, NoBindings()).first ?? 0,
                gateBasis: try snapshot.query(GuestColumnQuery.gateBasis, NoBindings()).first ?? 0, nameEdits: edits)
        }.value
    }
}

/// A store's credentials and gate.
private enum GuestColumnQuery: StoreQuery {
    /// `credentials.access`.
    case tokenAccess
    /// `identity_binding.gate_basis`.
    case gateBasis

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .tokenAccess: "SELECT access FROM credentials WHERE id = 1"
        case .gateBasis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        }
    }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A store's queued profile edits.
private enum GuestProfileEditQuery: StoreQuery {
    /// Their intent IDs, oldest first.
    case ids

    /// No parameters.
    typealias Bindings = NoBindings
    /// An intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'edge.profileEdit' ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
