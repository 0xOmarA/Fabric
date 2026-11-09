import CryptoKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestStore
import FabricWork
import Foundation

extension AppScene {
    /// Signs in a second account in the scene's root, after `signIn(access:api:)`, as login leaves one (the store bound
    /// to its own sealing item in the scene's Keychain, the custody check, the Olm account, the credentials and the
    /// registry row moved to `active`): the same user on the same server under its own account key and device, so the
    /// scene's room writers (which write the account's user, `AppScene.me`) seed its rooms too. The registry lists it
    /// after the first account, so the window shows the first at launch. With `registry` (a running process's), the row is
    /// written through it, so that process hears the accounts change as it does for an account signing in while it runs.
    /// With `token`, the account's requests carry its own credential, so a test can tell which account sent a request;
    /// by default it shares the first account's.
    func signInSecondAccount(
        access: TokenAccess = .member, registry running: AccountRegistry? = nil, token: AccessToken = AppScene.accessToken
    ) async throws -> RegisteredAccount {
        let account = try AccountKey("5ce9e5ce9e5ce9e5ce9e5ce9e5ce9e02")
        let device = try DeviceId("APPROLEDEV2")
        let store = StoreLocation(root: paths, account: account)
        let storeID = StoreID.random()
        try await StoreTemplates.createAccountStore(store, identity: storeID, modules: try AccountComposition.accountModules(), creator: .app)
        let key = (0..<32).map { UInt8(($0 * 13 + 7) % 256) }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        let host = FixedHost()
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: AppScene.me, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        let own = OwnDevice(user: AppScene.me, device: device, account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: UnreachableServer(), custody: OpenCustody()))
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        let tokens = IssuedTokens(access: token, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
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
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens, access: access), in: &txn)
            try txn.setLifecycle(.initialized)
        }
        let registry: AccountRegistry
        if let running {
            registry = running
        } else {
            registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        }
        let row = try await registry.create(
            NewRegistration(
                key: account, userId: AppScene.me, deviceId: device, homeserver: try HomeserverURL(validating: "https://offline.invalid"),
                access: access == .guest ? .guest : .member, replaces: .original, signIn: access == .guest ? .withoutPassword : .password))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw AppSceneError.registry
        }
        return active
    }
}
