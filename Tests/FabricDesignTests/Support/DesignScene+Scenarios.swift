import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricUI
import FabricTestHarness
import Foundation

/// The states a scene produces at render time instead of seeding them into the store (DESIGN.md 5.2 rows 17 to 19 and
/// 21), and the checks of the corpus expectations that read the server or the registry rather than the account store.
extension DesignScene {
    /// The users of every account the app's registry holds.
    func registeredUsers() async throws -> [UserId] {
        guard let process = composition.process else {
            throw DesignSceneFailure.notSignedIn
        }
        return await process.ownableAccounts().map(\.userId)
    }

    /// Whether the server's public directory lists `room` (row 14; the directory is browsed at render time, never
    /// synced, so the harness asks the server: a weaker oracle).
    func directoryLists(_ room: RoomId) async throws -> Bool {
        let answer = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/publicRooms", body: ["limit": 500]), as: me
        ).requiring(status: 200..<300, path: "/_matrix/client/v3/publicRooms")
        let chunk = try answer.document().root.member("chunk").elements()
        return try chunk.contains { try $0.decode(String.self, at: "room_id") == room.rawValue }
    }

    /// Whether the scene can produce `scenario` at render time: the fault is installed on the proxy in front of the
    /// live server and withdrawn again, the sign-in variant's server offers its method to a production sign-in form.
    /// For the faults this is a weaker oracle: it proves the injection works on this scene, while the state it makes is
    /// checked by the surface package that renders it (W14.5, W14.10, W14.13). The probe rules match a token no client
    /// holds, so the live account never meets them (a soft logout caught by the probe would end the scene's session).
    func canProduce(_ scenario: CorpusScenario) async throws -> Bool {
        let rule: ProxyMatch?
        let fault: ProxyFault?
        switch scenario {
        case .delayedSend:
            rule = ProxyMatch(method: .put, path: "/send/")
            fault = .delay(.seconds(5), at: .request)
        case .throttledUpload:
            rule = ProxyMatch(method: .post, path: "/_matrix/media/v3/upload")
            fault = .throttle(bytesPerSecond: 2_048)
        case .remoteJoin502:
            rule = ProxyMatch(method: .post, path: "/join/%23remote%3Aremote.test")
            fault = .replace(ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "Bad gateway"])), forward: .never)
        case .aclRefusal:
            rule = ProxyMatch(method: .post, path: "/join/")
            fault = .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Server is banned from this room"])), forward: .never)
        case .remoteDirectory502:
            rule = ProxyMatch(path: "/publicRooms", query: ["server": "remote.test"])
            fault = .replace(ReplacementResponse(status: 502, body: .json(["errcode": "M_UNKNOWN", "error": "Bad gateway"])), forward: .never)
        case .softLogout:
            rule = ProxyMatch(path: "/_matrix/client/v3/sync")
            fault = .replace(ReplacementResponse(status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "Soft logged out", "soft_logout": true])), forward: .never)
        case .offline:
            try await proxy.refuse()
            try await proxy.accept()
            return true
        case .notificationsDenied:
            return await DeniedPresenter().authorization() == .denied
        case .diskFull:
            return FileManager.default.isExecutableFile(atPath: "/usr/bin/hdiutil")
        case .passwordSignIn:
            return composition.window?.session != nil
        case .oauthSignIn:
            return try await variantOffersSignIn(InstanceVariant(suite: "design", listening: .reserved, oauth: .native)) { _, options in
                options.oauth != nil
            }
        case .registration:
            return try await variantOffersSignIn(DesignScene.variant) { surface, _ in
                surface.model.requestRegistration()
                try await self.settle("the registration form", timeout: .seconds(60)) { surface.registration != nil }
                return true
            }
        case .singleSignOn:
            let upstream = try await TuwunelInstance.start(InstanceVariant(suite: "design-sso-upstream", listening: .reserved, oauth: .native))
            started(StartedProcess(name: "tuwunel sso upstream", processIdentifier: upstream.process.processIdentifier))
            do {
                let offered = try await variantOffersSignIn(InstanceVariant(suite: "design-sso", sso: .upstream(issuer: upstream.baseURL))) { _, options in
                    !options.singleSignOn.isEmpty
                }
                await upstream.stop()
                return offered
            } catch {
                await upstream.stop(retaining: .keep)
                throw error
            }
        case .largeAccountList:
            return try await LargeAccountScene.listsEveryRoom()
        }
        guard var rule, let fault else {
            return false
        }
        rule.token = "design-probe-\(scenario.rawValue)"
        let id = try await proxy.addRule(rule, fault)
        try await proxy.removeRule(id)
        return true
    }

    /// Starts `variant`, looks it up in a production sign-in surface over the scene's process and returns whether the
    /// methods it offers satisfy `offered`; the server stops afterwards.
    private func variantOffersSignIn(_ variant: InstanceVariant, _ offered: @escaping (SignInSurface, SignInOptions) async throws -> Bool) async throws -> Bool {
        guard let process = composition.process, let window = composition.window else {
            throw DesignSceneFailure.notSignedIn
        }
        let other = try await TuwunelInstance.start(variant)
        started(StartedProcess(name: "tuwunel \(variant.oauth)", processIdentifier: other.process.processIdentifier))
        let surface = SignInSurface(process: process, sessions: browser, scheduler: window.scheduler) { _ in }
        surface.model.submitServer(other.baseURL.absoluteString)
        var result = false
        do {
            try await settle("the variant's sign-in methods", timeout: .seconds(60)) {
                if case .choosing = surface.model.state { true } else { false }
            }
            if case .choosing(let options, _) = surface.model.state {
                result = try await offered(surface, options)
            }
        } catch {
            await other.stop(retaining: .keep)
            throw error
        }
        surface.model.cancel()
        await other.stop()
        return result
    }
}

/// A presenter whose permission was denied: the health tier "notifications not authorized" (row 19) renders over a
/// scene composed with it.
actor DeniedPresenter: NotificationPresenter {
    /// Denied.
    func authorization() async -> PresenterAuthorization {
        .denied
    }

    /// Already answered; never shows a prompt.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .notGranted
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Refused.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}

/// Row 20: the large account of 3,000 rooms (W13.1's `seeded(.largeAccount)`), on its own server and signed in as its
/// own account through the production sign-in form.
enum LargeAccountScene {
    /// Whether Fabric, signed in to the large account, lists every one of its rooms.
    @MainActor
    static func listsEveryRoom() async throws -> Bool {
        let large = try await LargeAccount.prepare(suite: "design")
        let run = try await DesignScene.run(large.variant, account: .existing(large.manifest.main)) { scene in
            _ = try await scene.signIn()
            let expected = large.manifest.rooms.count
            try await scene.waitForStore("the large account's \(expected) rooms", timeout: .seconds(600)) { snapshot throws(StoreFailure) in
                try snapshot.query(DesignRoomCountQuery.summarised, NoBindings()).first.map { $0.value >= Int64(expected) } ?? false
            }
            return true
        }
        return run.value
    }
}

/// The number of rooms the store summarised.
enum DesignRoomCountQuery: StoreQuery {
    /// Every summarised room.
    case summarised

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = DesignCountRow

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_summary" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One count.
struct DesignCountRow: Sendable, SQLRowDecodable {
    /// The count.
    let value: Int64

    /// Decodes the count.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}
