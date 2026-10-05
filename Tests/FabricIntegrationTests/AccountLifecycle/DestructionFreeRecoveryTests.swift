import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricSQLite
import FabricStore
import FabricTestHarness
import Foundation
import Testing

/// Recovery never destroys (EI 1.7, 1.11, E5; C30, C59): definitive authentication answers retire the store in
/// the registry and nothing else, and storage faults change nothing at all. L1: tuwunel produces the
/// authentication answers.
struct DestructionFreeRecoveryTests {
    /// For each fault, what the processes do afterwards (another request, the custody check, the retirement of the
    /// verdict, a journal pass, an ownership attempt) leaves the store's files and the sealing-key item exactly as
    /// they were, and the registry keeps the account's device ID: `invalid_grant` and `soft_logout: false` end
    /// in `retired(.deviceRevoked)`, a newer schema, a keychain that cannot answer and a server answering every
    /// request with 500 keep the account `active`. Weaker scope for the two authentication faults: their
    /// snapshot is taken once the verdict is recorded, because the refresher's own `inFlight` mark before the
    /// refresh request (EI 1.10 step 2) is a legitimate store write that precedes the verdict; the item is
    /// compared by its store ID and watermark (the only fields Fabric ever rewrites) since that fixture's keychain
    /// is private to it.
    @Test(.timeLimit(.minutes(2)), arguments: RecoveryFault.allCases)
    func definitiveAuthAndStorageFaultsLeaveStoreAndKeyByteIdentical(fault: RecoveryFault) async throws {
        switch fault {
        case .invalidGrant, .softLogoutFalse:
            try await Self.authenticationFault(fault)
        case .newerSchema, .keychainUnavailable, .allServerErrors:
            try await Self.storageFault(fault)
        }
    }

    /// An OAuth session whose server ends the device: its refresh token was revoked (the refresh after the 401
    /// meets `invalid_grant`) or its access token was logged out (`soft_logout: false`).
    private static func authenticationFault(_ fault: RecoveryFault) async throws {
        let tokens = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .hardLogout)
        try await SessionFixture.with(tokens: tokens, suite: "w53-c30") { fixture in
            // Arrange
            switch fault {
            case .invalidGrant:
                guard case .oauth(let session) = fixture.session.credentials.api, let endpoint = session.revocationEndpoint,
                    case .issued(let refresh) = fixture.session.credentials.tokens.refresh
                else {
                    Issue.record("the OAuth session has no revocation endpoint or refresh token")
                    return
                }
                _ = try await fixture.coordinator.send(
                    OAuthRevoke(endpoint: endpoint, request: OAuthRevocationRequest(clientId: session.clientId, token: .refresh(refresh))),
                    scope: .anonymous(fixture.homeserver), options: SendOptions(trace: .random()))
            case .softLogoutFalse, .newerSchema, .keychainUnavailable, .allServerErrors:
                _ = try await HarnessHTTP(baseURL: fixture.instance.baseURL).send(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout", body: .object(JSONObject())),
                    bearer: fixture.session.credentials.tokens.access.revealForAuthorizationHeader())
            }
            _ = await fixture.whoami()
            let verdict = try await fixture.stage()
            let storeBefore = try StoreBytes.digest(fixture.store)
            let itemBefore = try await ItemFields.read(fixture.custodian, fixture.account)

            // Act
            let afterwards = await fixture.whoami()
            let root = FabricPaths(root: fixture.store.paths.directory.deletingLastPathComponent().deletingLastPathComponent())
            let custody = await StoreCustody(
                custodian: fixture.custodian, host: SessionHostDouble(), bindings: StoreBindingReader(profile: .host), root: root
            ).check(fixture.account, deadline: .background)
            let retirement = try await AccountRetirement(registry: fixture.registry).retire(fixture.account, reason: .deviceRevoked(.hardLogout))
            let pass = await RegistryJournalRunner(
                parts: JournalParts(
                    registry: fixture.registry, logouts: try await PendingServerLogouts.open(root, profile: .host), custodian: fixture.custodian,
                    planner: StoreServerLogoutPlanner(
                        custody: StoreCustody(
                            custodian: fixture.custodian, host: SessionHostDouble(), bindings: StoreBindingReader(profile: .host), root: root),
                        custodian: fixture.custodian, paths: root, profile: .host),
                    leases: FileWipeLeases(paths: root), notifications: NotificationRemovals(), sender: fixture.coordinator,
                    signals: CountingSignals(), paths: root, time: .system, jitter: .none)
            ).pass()

            // Assert
            guard case .retired(let reason) = verdict, case .deviceRevoked = reason else {
                Issue.record("\(fault): the session ended as \(verdict)")
                return
            }
            #expect(afterwards.networkFailure == .authentication(.notSignedIn), "\(fault)")
            guard case .usable = custody else {
                Issue.record("\(fault): the custody check found \(custody)")
                return
            }
            #expect(retirement == .alreadyRetired(reason), "\(fault)")
            #expect(pass.isEmpty, "\(fault)")
            #expect(try StoreBytes.digest(fixture.store) == storeBefore, "\(fault)")
            #expect(try await ItemFields.read(fixture.custodian, fixture.account) == itemBefore, "\(fault)")
            #expect(try await fixture.registry.account(fixture.account).deviceId == fixture.session.deviceId, "\(fault)")
            #expect(try await fixture.stage() == verdict, "\(fault)")
        }
    }

    /// A legacy session whose store a newer build migrated, whose keychain is locked, or whose server answers 500.
    private static func storageFault(_ fault: RecoveryFault) async throws {
        try await LogoutScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("c59-\(fault)")
            let item = scenario.namespace.sealingKeyItem(device.account)
            switch fault {
            case .newerSchema:
                try PlainStore.execute("UPDATE schema_module SET version = 2 WHERE module = 'account'", on: device.store)
            case .keychainUnavailable:
                scenario.keychain.set(.locked)
            case .allServerErrors:
                _ = try await scenario.proxy.addRule(.any, .replace(ReplacementResponse(status: 500, body: .text("<html>500</html>"), contentType: "text/html"), forward: .never))
            case .invalidGrant, .softLogoutFalse:
                break
            }
            let storeBefore = try StoreBytes.digest(device.store)
            let itemBefore = scenario.keychain.value(of: item)

            // Act
            let request = await netOutcome { () throws(NetworkFailure) in
                try await scenario.coordinator.read(
                    GetTokenOwner(), scope: .provisional(ProvisionalCredential(homeserver: scenario.homeserver, token: AccessToken(device.user.accessToken))),
                    options: ReadOptions(base: SendOptions(trace: .random()))
                ).value
            }
            let custody = await scenario.custody.check(device.account, deadline: .background)
            let pass = await scenario.journal().pass()
            let ownership: OwnershipAttempt =
                switch fault {
                case .newerSchema: await Self.attemptOwnership(of: device.store)
                case .keychainUnavailable, .allServerErrors, .invalidGrant, .softLogoutFalse: .notAttempted
                }

            // Assert
            switch fault {
            case .newerSchema:
                #expect(ownership == .refused(.schemaTooNew(try SchemaVersion(2))))
            case .keychainUnavailable:
                #expect(custody == .waitingForKey(.interactionRequired))
            case .allServerErrors:
                #expect(request.networkFailure == .serverUnavailable(status: 500))
                guard case .usable = custody else {
                    Issue.record("the custody check found \(custody)")
                    return
                }
            case .invalidGrant, .softLogoutFalse:
                break
            }
            #expect(pass.isEmpty, "\(fault)")
            #expect(try StoreBytes.digest(device.store) == storeBefore, "\(fault)")
            #expect(itemBefore != nil, "\(fault)")
            #expect(scenario.keychain.value(of: item) == itemBefore, "\(fault)")
            guard case .found(let row) = try await scenario.registry.account(device.account) else {
                Issue.record("\(fault): the registry lost the account")
                return
            }
            #expect(row.stage == .active, "\(fault)")
            #expect(row.deviceId == device.user.deviceID, "\(fault)")
        }
    }

    /// An ownership attempt on `store`: acquired (and released at once) or refused.
    private static func attemptOwnership(of store: StoreLocation) async -> OwnershipAttempt {
        guard let modules = try? LogoutScenario.modules else {
            return .notAttempted
        }
        do throws(OwnershipFailure) {
            let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
            _ = consume lease
            return .acquired
        } catch {
            return .refused(error)
        }
    }
}

/// The faults of C30 and C59.
enum RecoveryFault: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The refresh token was revoked: the token endpoint answers `invalid_grant`.
    case invalidGrant
    /// The device's access token was logged out: `M_UNKNOWN_TOKEN` with `soft_logout: false`.
    case softLogoutFalse
    /// A newer build migrated the store.
    case newerSchema
    /// The keychain cannot answer.
    case keychainUnavailable
    /// The server answers every request with 500.
    case allServerErrors

    /// The case name.
    var testDescription: String { rawValue }
}

/// What an ownership attempt did.
enum OwnershipAttempt: Sendable, Equatable {
    /// None was made.
    case notAttempted
    /// The lease was granted.
    case acquired
    /// It was refused.
    case refused(OwnershipFailure)
}

/// The bytes of a store's file and WAL, hashed: an unchanged digest means nothing was written.
enum StoreBytes {
    /// The SHA-256 of `store.sqlite` followed by its WAL, whichever exist.
    static func digest(_ store: StoreLocation) throws -> String {
        let path = store.paths.store.path(percentEncoded: false)
        let data = try [path, path + "-wal"].filter { FileManager.default.fileExists(atPath: $0) }.map { try Data(contentsOf: URL(filePath: $0)) }
        return SHA256.hash(data: data.reduce(Data(), +)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

/// The fields of a sealing-key item Fabric can ever rewrite or check: the store it names and its watermark.
struct ItemFields: Sendable, Equatable {
    /// The store ID.
    let storeID: StoreID
    /// The watermark.
    let watermark: CustodyWatermark

    /// The fields of `account`'s item, read through `custodian`.
    static func read(_ custodian: KeyCustodian, _ account: AccountKey) async throws -> ItemFields {
        guard case .present(let item) = await custodian.readSealingItem(account, deadline: .background) else {
            throw LogoutScenarioError.custody
        }
        return ItemFields(storeID: item.storeID, watermark: item.watermark)
    }
}

/// Plain SQL on an account store, outside Fabric's writer (a newer build's migration).
enum PlainStore {
    /// Runs `sql` with a plain connection and checkpoints the WAL.
    static func execute(_ sql: String, on store: StoreLocation) throws {
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute(sql)
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}

/// The Mac of `SessionFixture`, with its fixed answers.
struct SessionHostDouble: HostIdentitySource {
    /// The fixture's host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x55, count: 16))
    }

    /// The fixture's boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x66, count: 16))
    }
}

/// The registry lookup's device.
extension RegistryLookup {
    /// The device of a found row.
    var deviceId: DeviceId? {
        switch self {
        case .found(let row): row.deviceId
        case .confirmedAbsent: nil
        }
    }
}
