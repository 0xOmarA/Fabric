import CryptoKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPlatform
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The signed-in roots of the process, one per access and credential API, each signed in once as login leaves an
/// account and cloned into every scene that signs in (docs/TESTING.md 2, "Stores"): creating the store, binding it to its
/// sealing item, the custody check, the Olm account, the credentials and the registry row cost several power-safe
/// commits and a store creation, which each scene used to pay; a clone costs one copy-on-write copy of the closed files.
///
/// Every clone holds the same account key, store identity and sealing key; each scene places the sealing item in its own
/// in-memory Keychain under its own namespace, so no clone ever reads another's.
///
/// ```swift
/// let template = try await SignedInTemplates.shared.template(access: .member, api: .legacy)
/// try await template.clone(into: paths.root)
/// ```
actor SignedInTemplates {
    /// The process's templates.
    static let shared = SignedInTemplates()

    /// Each key's build, started by its first request.
    private var builds: [String: Task<SignedInTemplate, any Error>] = [:]

    /// No template built yet.
    private init() {}

    /// The template for `access` and `api`, signed in on the first request; later requests wait for that build.
    func template(access: TokenAccess, api: CredentialAPI, refresh: RefreshTokenGrant = .notIssued) async throws -> SignedInTemplate {
        let key = "\(access)-\(api)-\(refresh)"
        if let build = builds[key] {
            return try await build.value
        }
        let build = Task.detached { try await Self.signIn(access: access, api: api, refresh: refresh) }
        builds[key] = build
        return try await build.value
    }

    /// Signs in one account under a root of its own in the process's scratch folder, as `AppScene.signIn` documents.
    private static func signIn(access: TokenAccess, api: CredentialAPI, refresh: RefreshTokenGrant) async throws -> SignedInTemplate {
        let root = try TestScratch.processFolder()
            .appending(path: "app-scene-templates", directoryHint: .isDirectory)
            .appending(path: "\(access)-\(api)-\(refresh == .notIssued ? "" : "refresh-")\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = FabricPaths(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("template-\(UUID().uuidString.prefix(8))")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: ManualTimeSource().timeSource)
        let account = try AccountKey("5ce9e5ce9e5ce9e5ce9e5ce9e5ce9e00")
        let device = try DeviceId("APPROLEDEV")
        let store = StoreLocation(root: paths, account: account)
        let storeID = StoreID.random()
        try await StoreTemplates.createAccountStore(store, identity: storeID, modules: try AccountComposition.accountModules(), creator: .app)
        let key = (0..<32).map { UInt8(($0 * 11 + 5) % 256) }
        let sealingItem = [1] + storeID.bytes + key + Array(repeating: 0, count: 8)
        keychain.place(namespace.sealingKeyItem(account), bytes: sealingItem)
        let host = FixedHost()
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: AppScene.me, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        let own = OwnDevice(user: AppScene.me, device: device, account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: UnreachableServer(), custody: OpenCustody()))
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        let tokens = IssuedTokens(access: AppScene.accessToken, refresh: refresh, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        let sealing = custodian.sealingKey(for: account)
        try await AppScene.write(asOwnerOf: store, sealing: sealing, projections: false, context: AppScene.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .background) else {
            throw AppSceneError.custody
        }
        try await AppScene.write(asOwnerOf: store, sealing: sealing, projections: false, context: AppScene.context) { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            try CredentialsRecord.create(NewCredentials(api: api, tokens: tokens, access: access), in: &txn)
            try txn.setLifecycle(.initialized)
        }
        let active = try await register(account, device: device, access: access, in: paths)
        return SignedInTemplate(root: root, account: active, sealingItem: sealingItem)
    }

    /// Writes the account's registry row and moves it to `active`, as account creation does; the registry closes when
    /// this returns, so the template's files are closed before any clone.
    private static func register(_ account: AccountKey, device: DeviceId, access: TokenAccess, in paths: FabricPaths) async throws -> RegisteredAccount {
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        let homeserver = try HomeserverURL(validating: "https://offline.invalid")
        let rowAccess: AccountAccess =
            switch access {
            case .member: .member
            case .guest: .guest
            }
        let row = try await registry.create(
            NewRegistration(key: account, userId: AppScene.me, deviceId: device, homeserver: homeserver, access: rowAccess, replaces: .original, signIn: rowAccess == .guest ? .withoutPassword : .password))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw AppSceneError.registry
        }
        return active
    }
}

/// One signed-in root: its folder, the account it holds and the sealing item that account's store is bound to.
struct SignedInTemplate: Sendable {
    /// The template root, never opened again after its build.
    let root: URL
    /// The account as its registry row reads.
    let account: RegisteredAccount
    /// The sealing item's bytes, which each scene places in its own Keychain.
    let sealingItem: [UInt8]

    /// Copies every file of the template root into `destination` (an empty scene root) as copy-on-write clones, on a
    /// thread of its own (blocking file work stays off the main actor and the cooperative pool).
    func clone(into destination: URL) async throws {
        let root = root
        let copied = await BlockingThread.run("scene.template.clone") { () -> Result<Void, CloneFailure> in
            do {
                let manager = FileManager.default
                for item in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                    try manager.copyItem(at: item, to: destination.appending(path: item.lastPathComponent))
                }
                return .success(())
            } catch {
                return .failure(CloneFailure(reason: "\(error)"))
            }
        }
        try copied.get()
    }
}

/// Why a template root could not be cloned into a scene.
struct CloneFailure: Error, Sendable {
    /// The file system's error, as text.
    let reason: String
}
