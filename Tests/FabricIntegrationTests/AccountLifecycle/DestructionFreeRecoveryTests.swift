import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricSQLite
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Recovery never destroys (EI 1.7, 1.11, E5; C30, C59): definitive authentication answers retire the store in
/// the registry and nothing else, and storage faults change nothing at all. L1: tuwunel produces the
/// authentication answers.
@Suite(.scratchDirectory)
struct DestructionFreeRecoveryTests {
    /// For each fault, what the processes do afterwards (another request, the custody check, the retirement of the
    /// verdict, a journal pass, an ownership attempt) leaves the store's files and the sealing-key item exactly as
    /// they were, and the registry keeps the account's device ID: `invalid_grant` and `soft_logout: false` end
    /// in `retired(.deviceRevoked)`, a newer schema, a keychain that cannot answer and a server answering every
    /// request with 500 keep the account `active`. Weaker scope for the two authentication faults: their
    /// snapshot is taken once the verdict is recorded, because the refresher's own `inFlight` mark before the
    /// refresh request (EI 1.10 step 2) is a legitimate store write that precedes the verdict; the item is
    /// compared by its store ID and watermark (the only fields Fabric ever rewrites) since that fixture's keychain
    /// is private to it. The cases run one after another on the test's one reserved server slot.
    @Test(.reservedServerSlots(1), .serialized, .timeLimit(.minutes(2)), arguments: RecoveryFault.allCases)
    func definitiveAuthAndStorageFaultsLeaveStoreAndKeyByteIdentical(fault: RecoveryFault) async throws {
        // Arrange
        let observe: @Sendable (RecoveryFault) async throws -> RecoveryObservation =
            switch fault {
            case .invalidGrant, .softLogoutFalse: Self.authenticationFault
            case .newerSchema, .keychainUnavailable, .allServerErrors: Self.storageFault
            }

        // Act
        let observation = try await observe(fault)

        // Assert
        #expect(observation.evidence == fault.expectedEvidence)
        #expect(observation.stageAtVerdict == observation.stageAfter)
        #expect(fault.expectsRetirement ? observation.stageAfter.isDeviceRevoked : observation.stageAfter == .active)
        #expect(observation.passResumed == 0)
        #expect(observation.storeAfter == observation.storeBefore)
        #expect(observation.itemAfter == observation.itemBefore)
        #expect(observation.itemBefore != .absent)
        #expect(observation.deviceAfter == observation.device)
    }

    /// An OAuth session whose server ends the device: its refresh token was revoked (the refresh after the 401
    /// meets `invalid_grant`) or its access token was logged out (`soft_logout: false`); then another request, the
    /// custody check, the retirement of the verdict and a journal pass.
    private static func authenticationFault(_ fault: RecoveryFault) async throws -> RecoveryObservation {
        let tokens = TokenPolicy.shortLived(access: .seconds(3_600), refresh: .seconds(3_600), grace: .zero, expiredRefresh: .hardLogout)
        return try await SessionFixture.with(tokens: tokens, suite: "w53-c30") { fixture in
            switch fault {
            case .invalidGrant:
                guard case .oauth(let session) = fixture.session.credentials.api, let endpoint = session.revocationEndpoint,
                    case .issued(let refresh) = fixture.session.credentials.tokens.refresh
                else {
                    throw LogoutScenarioError.registry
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
            let itemBefore = await ItemImage.fields(fixture.custodian, fixture.account)
            let afterwards = await fixture.whoami()
            let root = FabricPaths(root: fixture.store.paths.directory.deletingLastPathComponent().deletingLastPathComponent())
            let custody = StoreCustody(custodian: fixture.custodian, host: SessionHostDouble(), bindings: StoreBindingReader(profile: .host), root: root)
            let verdictAgain = await custody.check(fixture.account, deadline: .background)
            let retirement = try await AccountRetirement(registry: fixture.registry).retire(fixture.account, reason: .deviceRevoked(.hardLogout))
            let pass = await RegistryJournalRunner(
                parts: JournalParts(
                    registry: fixture.registry, logouts: try await PendingServerLogouts.open(root, profile: .host), custodian: fixture.custodian,
                    planner: StoreServerLogoutPlanner(custody: custody, custodian: fixture.custodian, paths: root, profile: .host),
                    leases: FileWipeLeases(paths: root), notifications: NotificationRemovals(), sender: fixture.coordinator,
                    signals: CountingSignals(), paths: root, time: .system, jitter: .none)
            ).pass()
            let evidence: RecoveryEvidence =
                switch (afterwards.networkFailure, verdictAgain, retirement) {
                case (.authentication(.notSignedIn), .usable, .alreadyRetired): .refusedAfterRetirementWithStoreUsable
                default: .unexpected("\(String(describing: afterwards.networkFailure)), \(verdictAgain), \(retirement)")
                }
            return RecoveryObservation(
                evidence: evidence, stageAtVerdict: verdict, stageAfter: try await fixture.stage(), passResumed: pass.count,
                storeBefore: storeBefore, storeAfter: try StoreBytes.digest(fixture.store), itemBefore: itemBefore,
                itemAfter: await ItemImage.fields(fixture.custodian, fixture.account), device: fixture.session.deviceId,
                deviceAfter: try await fixture.registry.account(fixture.account).deviceId)
        }
    }

    /// A legacy session whose store a newer build migrated, whose keychain is locked, or whose server answers 500;
    /// then a request, the custody check, a journal pass and, for the newer schema, an ownership attempt.
    private static func storageFault(_ fault: RecoveryFault) async throws -> RecoveryObservation {
        try await LogoutScenario.with { scenario in
            let device = try await scenario.signIn("c59-\(fault)")
            let item = scenario.namespace.sealingKeyItem(device.account)
            // One past the version this build writes, so the store is newer than the build whatever version is current.
            let newerVersion = try AccountModule.currentVersion.next()
            switch fault {
            case .newerSchema:
                try PlainStore.execute("UPDATE schema_module SET version = \(newerVersion.value) WHERE module = 'account'", on: device.store)
            case .keychainUnavailable:
                scenario.keychain.set(.locked)
            case .allServerErrors:
                _ = try await scenario.proxy.addRule(
                    .any, .replace(ReplacementResponse(status: 500, body: .text("<html>500</html>"), contentType: "text/html"), forward: .never))
            case .invalidGrant, .softLogoutFalse:
                break
            }
            let stageAtFault = try await scenario.registry.account(device.account).stage
            let storeBefore = try StoreBytes.digest(device.store)
            let itemBefore = ItemImage.bytes(scenario.keychain.value(of: item))
            let request = await netOutcome { () throws(NetworkFailure) in
                try await scenario.coordinator.read(
                    GetTokenOwner(),
                    scope: .provisional(ProvisionalCredential(homeserver: scenario.homeserver, token: AccessToken(device.user.accessToken))),
                    options: ReadOptions(base: SendOptions(trace: .random()))
                ).value
            }
            let custody = await scenario.custody.check(device.account, deadline: .background)
            let pass = await scenario.journal().pass()
            let evidence: RecoveryEvidence =
                switch fault {
                case .newerSchema:
                    await Self.attemptOwnership(of: device.store) == .refused(.schemaTooNew(newerVersion))
                        ? .ownershipRefusedAsTooNew : .unexpected("ownership")
                case .keychainUnavailable:
                    custody == .waitingForKey(.interactionRequired) ? .custodyWaitsForKey : .unexpected("\(custody)")
                case .allServerErrors:
                    request.networkFailure == .serverUnavailable(status: 500) ? .serverAnswered500 : .unexpected("\(request)")
                case .invalidGrant, .softLogoutFalse:
                    .unexpected("not a storage fault")
                }
            return RecoveryObservation(
                evidence: evidence, stageAtVerdict: stageAtFault, stageAfter: try await scenario.registry.account(device.account).stage,
                passResumed: pass.count, storeBefore: storeBefore, storeAfter: try StoreBytes.digest(device.store), itemBefore: itemBefore,
                itemAfter: .bytes(scenario.keychain.value(of: item)), device: device.user.deviceID,
                deviceAfter: try await scenario.registry.account(device.account).deviceId)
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

    /// What the fault's run must show besides the unchanged bytes.
    var expectedEvidence: RecoveryEvidence {
        switch self {
        case .invalidGrant, .softLogoutFalse: .refusedAfterRetirementWithStoreUsable
        case .newerSchema: .ownershipRefusedAsTooNew
        case .keychainUnavailable: .custodyWaitsForKey
        case .allServerErrors: .serverAnswered500
        }
    }

    /// Whether the fault is a definitive answer that retires the store.
    var expectsRetirement: Bool {
        switch self {
        case .invalidGrant, .softLogoutFalse: true
        case .newerSchema, .keychainUnavailable, .allServerErrors: false
        }
    }
}

/// What a fault's run observed.
struct RecoveryObservation: Sendable {
    /// The fault's own evidence.
    let evidence: RecoveryEvidence
    /// The stage once the fault's verdict was recorded.
    let stageAtVerdict: AccountStage
    /// The stage after the processes reacted.
    let stageAfter: AccountStage
    /// How many journals a pass resumed.
    let passResumed: Int
    /// The store's digest at the verdict.
    let storeBefore: String
    /// The store's digest afterwards.
    let storeAfter: String
    /// The sealing-key item at the verdict.
    let itemBefore: ItemImage
    /// The item afterwards.
    let itemAfter: ItemImage
    /// The device the account was signed in on.
    let device: DeviceId
    /// The device the registry names afterwards.
    let deviceAfter: DeviceId?
}

/// The fault-specific part of an observation.
enum RecoveryEvidence: Sendable, Equatable {
    /// After retirement requests fail as signed out and the custody check still finds the store usable.
    case refusedAfterRetirementWithStoreUsable
    /// Ownership was refused with `schemaTooNew`.
    case ownershipRefusedAsTooNew
    /// The custody check waits for the key.
    case custodyWaitsForKey
    /// The server answered 500.
    case serverAnswered500
    /// Something else happened.
    case unexpected(String)
}

/// A sealing-key item as a test can see it.
enum ItemImage: Sendable, Equatable {
    /// The item's bytes, read from the test keychain.
    case bytes([UInt8])
    /// The item's store ID and watermark, read through the custodian.
    case fields(ItemFields)
    /// No item.
    case absent

    /// The image of `bytes`.
    static func bytes(_ bytes: [UInt8]?) -> ItemImage {
        bytes.map(ItemImage.bytes) ?? .absent
    }

    /// The fields of `account`'s item, read through `custodian`.
    static func fields(_ custodian: KeyCustodian, _ account: AccountKey) async -> ItemImage {
        guard case .present(let item) = await custodian.readSealingItem(account, deadline: .background) else {
            return .absent
        }
        return .fields(ItemFields(storeID: item.storeID, watermark: item.watermark))
    }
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

    /// The stage of a found row; a missing row fails the test's run.
    var stage: AccountStage {
        get throws {
            guard case .found(let row) = self else {
                throw LogoutScenarioError.registry
            }
            return row.stage
        }
    }
}

/// Retirement stages.
extension AccountStage {
    /// Whether the stage is a retirement because the server destroyed the device.
    var isDeviceRevoked: Bool {
        if case .retired(.deviceRevoked) = self {
            return true
        }
        return false
    }
}
