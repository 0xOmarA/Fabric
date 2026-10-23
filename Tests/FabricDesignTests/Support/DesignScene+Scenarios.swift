import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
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
    /// live server and withdrawn again, the sign-in variant's server offers its method to a production sign-in form,
    /// and row 19's notification and disk tiers are made for real in a scene of their own (`HealthScene`), whose
    /// window must show their banner. For the proxy faults this is a weaker oracle: it proves the injection works on
    /// this scene, while the state it makes is checked by the surface package that renders it (W14.5, W14.10, W14.13).
    /// The probe rules match a token no client holds, so the live account never meets them (a soft logout caught by
    /// the probe would end the scene's session). A state shown once is not checked again.
    func canProduce(_ scenario: CorpusScenario) async throws -> Bool {
        if produced.contains(scenario) {
            return true
        }
        let holds = try await produces(scenario)
        if holds {
            produced.insert(scenario)
        }
        return holds
    }

    /// Whether `scenario` can be produced now (`canProduce(_:)` without its memory).
    private func produces(_ scenario: CorpusScenario) async throws -> Bool {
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
            return try await HealthScene.notificationsDenied() == .banner(HealthScene.notificationsDeniedBanner)
        case .diskFull:
            return try await HealthScene.diskFull() == .banner(HealthScene.diskFullBanner)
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
/// scene composed with it (`DesignScene.run(presenter: .denied)`).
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

/// Row 19's notification and storage tiers, each made in a scene of its own through the production composition: the
/// app's authorization monitor reads a denied presenter, or the account's store, on a disk image the scene fills,
/// fails its writes as sync brings messages in; either way the process's health board publishes the problem and
/// the window's health banner (ES 1.8.11) selects it. What the scene returns is the banner its window shows.
enum HealthScene {
    /// The banner of a denied notification permission (PN 1.8.1).
    static let notificationsDeniedBanner = HealthBanner.delivery(.notificationsNotAuthorized(.denied))
    /// The banner of a full disk (BB 5.2 `diskFull`).
    static let diskFullBanner = HealthBanner.storage(.unavailable(.full))
    /// The messages sent into the full disk: with `paddingLength` characters each they carry about 1.1 MB, more than
    /// the store's write-ahead log and free pages, which SQLite rewrites in place without asking the volume for space.
    static let messages = 24
    /// Characters of incompressible padding per message.
    static let paddingLength = 48_000

    /// The banner a signed-in window composed with a denied presenter shows within a minute.
    @MainActor
    static func notificationsDenied() async throws -> BannerSelection {
        let run = try await DesignScene.run(presenter: .denied) { scene in
            _ = try await scene.signIn()
            return try await scene.healthBanner(becoming: notificationsDeniedBanner, timeout: .seconds(60))
        }
        return run.value
    }

    /// The banner a signed-in window whose data root is on a disk image shows within two minutes of the disk filling
    /// while the account's own messages arrive by sync (sent by its registration's own device over the raw API, into
    /// a room it created). The space is freed again before the scene quits, so the app ends as it always does.
    @MainActor
    static func diskFull() async throws -> BannerSelection {
        let run = try await DesignScene.run(storage: .diskImage) { scene in
            _ = try await scene.signIn()
            guard let disk = scene.disk else {
                throw DesignSceneFailure.noDiskImage
            }
            let created = try await scene.instance.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "Disk Full"]), as: scene.me
            ).requiring(status: 200..<300, path: "/_matrix/client/v3/createRoom")
            let room = try created.document().root.decode(String.self, at: "room_id")
            guard let escapedRoom = room.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) else {
                throw HarnessFailure.malformed(what: "room id", reason: room)
            }
            try await scene.waitForStore("the room before the disk fills") { snapshot throws(StoreFailure) in
                try snapshot.query(DesignRoomCountQuery.summarised, NoBindings()).first.map { $0.value >= 1 } ?? false
            }
            let remainder = try DiskRemainder.reserve(on: disk.mountPoint)
            let remainderFile = remainder.file
            defer {
                try? disk.releaseSpace()
                try? FileManager.default.removeItem(at: remainderFile)
            }
            _ = try disk.exhaustSpace()
            remainder.fill()
            for _ in 0..<messages {
                let path = "/_matrix/client/v3/rooms/\(escapedRoom)/send/m.room.message/\(UUID().uuidString)"
                _ = try await scene.instance.request(
                    RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": .string(DiskRemainder.padding(paddingLength))]), as: scene.me
                ).requiring(status: 200..<300, path: path)
            }
            return try await scene.healthBanner(becoming: diskFullBanner, timeout: .seconds(120))
        }
        return run.value
    }
}

/// The file that takes what a disk image's `exhaustSpace` leaves (its 256 KB writes stop at the first one that does not
/// fit), so the store's next write fails too.
///
/// It is created and opened by `reserve` while the volume still has room, before `exhaustSpace` runs, and only written
/// by `fill` afterwards: creating a file on a volume that is already full fails, and whether any room is left once
/// `exhaustSpace` returns depends on what the running app has just written. Writing to a file that is already open
/// needs no new directory entry, so `fill` cannot fail that way; a volume the app already filled leaves it nothing to
/// write, which is the full volume it exists to reach. Noncopyable, so a reservation is filled at most once and its
/// handle closed when it is.
struct DiskRemainder: ~Copyable {
    /// The remainder file on the volume; the caller removes it once the disk may have room again.
    let file: URL
    /// The handle `fill` writes through, open since `reserve`.
    private let handle: FileHandle

    /// Creates the empty remainder file on the volume at `volume` and opens it for writing. Call it before the
    /// volume is exhausted.
    static func reserve(on volume: URL) throws(HarnessFailure) -> DiskRemainder {
        let file = volume.appending(path: ".ballast-remainder", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw .diskImage(command: "create remainder ballast", reason: file.path(percentEncoded: false))
        }
        do {
            return DiskRemainder(file: file, handle: try FileHandle(forWritingTo: file))
        } catch {
            /* FileHandle only throws Cocoa errors; their text is the reason. */
            throw .diskImage(command: "open remainder ballast", reason: "\(error)")
        }
    }

    /// Private, so a remainder only exists as `reserve` made it: created and open.
    private init(file: URL, handle: FileHandle) {
        self.file = file
        self.handle = handle
    }

    /// Writes 4 KB chunks into the reserved file until one fails with no space left, and returns how many bytes it
    /// wrote (none when something else already took every byte).
    @discardableResult
    consuming func fill() -> Int {
        let chunk = Data(count: 4_096)
        var written = 0
        /* The first failed write is the full volume this method exists to reach. */
        while (try? handle.write(contentsOf: chunk)) != nil {
            written += chunk.count
        }
        return written
    }

    /// Closes the handle, whether or not the reservation was filled.
    deinit {
        try? handle.close()
    }

    /// `length` random letters and digits, so neither the server nor the store can compress them away.
    static func padding(_ length: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<length).compactMap { _ in alphabet.randomElement() })
    }
}

extension DesignScene {
    /// The banner the shown account's window selects once it is `banner`, or whatever it selects when `timeout` ran
    /// out first, running the window's frames meanwhile.
    func healthBanner(becoming banner: HealthBanner, timeout: Duration) async throws -> BannerSelection {
        guard let session = shownSession() else {
            throw DesignSceneFailure.notSignedIn
        }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            try await runFrames()
            let shown = session.health.selection
            guard shown != .banner(banner), ContinuousClock.now < deadline else {
                return shown
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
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
