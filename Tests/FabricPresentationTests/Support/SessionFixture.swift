import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One account as login leaves it (EI 1.8, 1.9): the registry row, the account store with its identity binding and
/// sealed credentials, and the sealing-key item in an in-memory Keychain that can be locked; then a fresh
/// process's view of it: a new custodian, reader pool and credential store, as a relaunch builds them.
///
/// Session models under test read it through the production `RegistrySessionFacts`, so the credential read, the
/// custody check and the registry are EI's own code.
///
/// Every custodian measures its Keychain deadlines (`.launch` is 50 ms) on `custodyClock`, a manual time source
/// nothing advances: a custody check always ends with the in-memory Keychain's answer, never with a deadline that a
/// busy machine let pass (FabricAccountTests covers the deadline itself). The store is cloned from the process's
/// template (`StoreTemplates`), and the steps that open SQLite run `@concurrent`, off the main actor the session
/// tests run on.
struct SessionFixture: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The account's device.
    static let device = try! DeviceId("SESSIONDEVICE")

    /// The data root.
    let paths: FabricPaths
    /// The account.
    let account: AccountKey
    /// The in-memory Keychain.
    let keychain: TestKeychain
    /// The Keychain namespace of the run.
    let namespace: KeychainNamespace
    /// The registry.
    let registry: AccountRegistry
    /// The process signals.
    let signals: TestSignals
    /// The clocks of every custodian's Keychain deadlines, which nothing advances.
    let custodyClock: ManualTimeSource

    /// A signed-in account under a scratch root, made off the main actor.
    @concurrent static func signedIn() async throws -> SessionFixture {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "session"))
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let keychain = TestKeychain()
        let namespace = KeychainNamespace.testRun("w102-\(UUID().uuidString.prefix(8))")
        let signals = TestSignals()
        let custodyClock = ManualTimeSource()
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let store = StoreLocation(root: paths, account: account)
        let modules = try AccountComposition.accountModules()
        let storeID = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let key = (0..<32).map { _ in UInt8.random(in: 0...255) }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: custodyClock.timeSource)
        let host = FixedHost()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: me, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw SessionFixtureError.custody
        }
        let tokens = IssuedTokens(access: AccessToken("token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
        }
        await writer.release()
        let row = try await registry.create(
            NewRegistration(key: account, userId: me, deviceId: device, homeserver: try HomeserverURL(validating: "https://example.org")))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw SessionFixtureError.registry
        }
        return SessionFixture(
            paths: paths, account: account, keychain: keychain, namespace: namespace, registry: registry, signals: signals, custodyClock: custodyClock)
    }

    /// Moves the registry row to `stage`.
    func transition(to stage: AccountStage) async throws {
        guard case .found(let row) = try await registry.account(account),
            case .applied = try await registry.transition(account, from: row.sequence, to: stage)
        else {
            throw SessionFixtureError.registry
        }
    }

    /// A relaunched process's session facts: a fresh custodian, reader pool and credential store with the account
    /// attached, before any custody check of this process published the sealing key, reading `restrictions`. Opens the
    /// readers off the main actor.
    @concurrent func relaunch(restrictions: RestrictionBoard = RestrictionBoard()) async throws -> RelaunchedProcess {
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: custodyClock.timeSource)
        let credentials = CredentialStore(registry: registry)
        let readers = try ReaderPool(
            store: StoreLocation(root: paths, account: account), connections: ReaderCount(1), profile: .host, sealing: custodian.sealingKey(for: account))
        return RelaunchedProcess(
            fixture: self, custodian: custodian, credentials: credentials, readers: readers,
            facts: RegistrySessionFacts(registry: registry, credentials: credentials, signals: signals, restrictions: restrictions))
    }

    /// The SHA-256 of every data file under the account's directory, by name: the databases and their write-ahead
    /// logs, not the `-shm` index SQLite rebuilds at every open, nor lock files. Reads the files off the main actor.
    @concurrent func storeDigests() async throws -> [String: String] {
        let folder = StoreLocation(root: paths, account: account).paths.store.deletingLastPathComponent()
        var digests: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        where !name.hasSuffix("-shm") && !name.hasSuffix(".lock") {
            let url = folder.appending(path: name)
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                continue
            }
            digests[name] = SHA256.hash(data: try Data(contentsOf: url)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        }
        return digests
    }

    /// The sealing-key item's bytes.
    var sealingItem: [UInt8]? {
        keychain.value(of: namespace.sealingKeyItem(account))
    }

    /// The clock commit contexts read: nothing advances it, so every fixture commit carries the same instant.
    static let clock = ManualClock()

    /// A commit context at the fixture clock's instant.
    static var context: CommitContext {
        let now = clock.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// A relaunched process's view of the account.
struct RelaunchedProcess: Sendable {
    /// The fixture.
    let fixture: SessionFixture
    /// The process's custodian.
    let custodian: KeyCustodian
    /// The process's credential store.
    let credentials: CredentialStore
    /// The process's readers.
    let readers: ReaderPool
    /// The session facts over them.
    let facts: RegistrySessionFacts

    /// Attaches the account to the credential store as a process that does not own it.
    func attach() async {
        await credentials.attach(fixture.account, readers: readers, route: .nonOwner(NoRefreshRequests()))
    }

    /// Runs this process's custody check, which publishes the sealing key when the Keychain answers.
    func checkCustody() async -> Bool {
        let custody = StoreCustody(custodian: custodian, host: FixedHost(), bindings: StoreBindingReader(profile: .host), root: fixture.paths)
        guard case .usable = await custody.check(fixture.account, deadline: .launch) else {
            return false
        }
        return true
    }
}

/// Why the fixture could not be set up.
enum SessionFixtureError: Error {
    /// The new store's custody check did not find it usable.
    case custody
    /// A registry transition was refused.
    case registry
}

/// No owner to ask for a refresh.
struct NoRefreshRequests: RefreshRequesting {
    /// Asks no one.
    func requestRefresh(for account: AccountKey) async {}
}

/// A Mac with fixed answers.
struct FixedHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x35, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x53, count: 16))
    }
}

/// Process signals that stay inside the test: `post` delivers to every `incoming()` stream.
final class TestSignals: ProcessSignals {
    /// The open streams.
    private let streams = TrackedFanOut<ProcessSignal>(buffering: .unbounded)

    /// Signals with no listeners.
    init() {}

    /// Delivers `signal` to every listener.
    func post(_ signal: ProcessSignal) {
        streams.publish(signal)
    }

    /// A new listener.
    func incoming() -> TrackedStream<ProcessSignal> {
        streams.subscribe()
    }
}

/// A Keychain in memory with the system's add, update, read and delete semantics, which can refuse interaction
/// (`errSecInteractionNotAllowed`, the locked or dialog-pending Keychain of C56).
final class TestKeychain: KeychainBackend {
    /// The items and whether interaction is allowed.
    private let state = Mutex(TestKeychainState())

    /// An empty, answering Keychain.
    init() {}

    /// Writes an item as login left it.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// The item's value, if any.
    func value(of item: KeychainItemName) -> [UInt8]? {
        state.withLock { $0.items[item] }
    }

    /// Refuses or allows interaction.
    func setAnswering(_ answering: Bool) {
        state.withLock { $0.answering = answering }
    }

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        state.withLock { state in
            guard state.answering else {
                return .failed(.interactionNotAllowed)
            }
            return state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound)
        }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        state.withLock { state in
            guard state.answering else {
                return .interactionNotAllowed
            }
            guard state.items[item] == nil else {
                return .duplicateItem
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        state.withLock { state in
            guard state.answering else {
                return .interactionNotAllowed
            }
            guard state.items[item] != nil else {
                return .itemNotFound
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        state.withLock { state in
            guard state.answering else {
                return .interactionNotAllowed
            }
            return state.items.removeValue(forKey: item) == nil ? .itemNotFound : .success
        }
    }
}

/// The state of a `TestKeychain`.
private struct TestKeychainState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// Whether interaction is allowed.
    var answering = true
}

/// A session removal that does what the logout journal's first step does, so a removal called by mistake changes
/// the registry; it records every consent it receives.
final class RegistryRemoval: SessionRemoval {
    /// The registry.
    private let registry: AccountRegistry
    /// The consents received.
    private let received = Mutex<[DestructiveConsent]>([])

    /// A removal over `registry`.
    init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// The consents received, in order.
    var consents: [DestructiveConsent] {
        received.withLock { $0 }
    }

    /// Records the consent and moves the account to `loggingOut(.stoppingOwners)`.
    func removeRetiredSession(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure) {
        received.withLock { $0.append(consent) }
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(account) else {
                throw .accountNotFound(account)
            }
            _ = try await registry.transition(account, from: row.sequence, to: .loggingOut(.stoppingOwners))
        } catch {
            throw .registry(error)
        }
    }
}
