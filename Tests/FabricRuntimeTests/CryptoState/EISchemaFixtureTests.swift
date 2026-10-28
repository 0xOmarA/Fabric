import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The checked-in fixtures of the `account` and `e2ee` modules (C7, EI 2.2): every released version
/// migrates to this build's version and its sealed state still decrypts, and a store whose module is newer
/// than this build is refused for writing and left byte-identical.
@Suite(.serialized, .scratchDirectory)
struct EISchemaFixtureTests {
    /// Each fixture of every version of `account` and `e2ee` migrates to the current version, and the owner reports
    /// steps exactly when one of the store's modules (its own, the other EI module or a data-core module a later
    /// build moved) was missing or behind; afterwards the
    /// `e2ee` fixture's Olm session and inbound Megolm session decrypt the ciphertexts vodozemac encrypted for
    /// them at generation time (EI 4.1 L2), its outbound session continues at the stored index (weaker
    /// oracle: checked by Fabric's own inbound copy from the stored index-0 key), its keys open with their
    /// public halves, and the `account` fixture's sealed credentials, watermark, gate and checklist read
    /// back. A copy whose module claims the next version is refused by the owner, opens read-only and keeps
    /// its exact bytes.
    @Test func e2eeModuleFixturesMigrateAndDecrypt() async throws {
        // Arrange
        let cases = [
            FixtureVersions(module: AccountModule.id, current: AccountModule.currentVersion),
            FixtureVersions(module: E2EEModule.id, current: E2EEModule.currentVersion),
        ].flatMap(\.all)
        let missing = cases.filter { !SchemaFixtureFiles.exists($0.module, $0.version) }
        let e2eeSidecar = try JSONDecoder().decode(
            E2EEFixtureSidecar.self,
            from: Data(contentsOf: SchemaFixtureFiles.sidecar(E2EEModule.id, E2EEModule.currentVersion)))
        let accountSidecar = try JSONDecoder().decode(
            AccountFixtureSidecar.self,
            from: Data(contentsOf: SchemaFixtureFiles.sidecar(AccountModule.id, AccountModule.currentVersion)))

        // Act
        var migrations: [FixtureMigration] = []
        for fixtureCase in cases {
            migrations.append(try await FixtureMigration.run(fixtureCase))
        }
        let e2ee = try await E2EEReadBack.read(
            try CryptoStore.copyOfFixture(E2EEModule.id, E2EEModule.currentVersion), sidecar: e2eeSidecar)
        let account = try await AccountReadBack.read(
            try CryptoStore.copyOfFixture(AccountModule.id, AccountModule.currentVersion))
        var newer: [NewerModuleOutcome] = []
        for module in [AccountModule.id, E2EEModule.id] {
            newer.append(try await NewerModuleOutcome.attempt(module))
        }

        // Assert
        #expect(missing.isEmpty, "missing fixtures: \(missing)")
        #expect(migrations.count == cases.count)
        for migration in migrations {
            #expect(migration.versionAfter == migration.current.value, "\(migration.fixture)")
            #expect((migration.outcome == .upToDate) == (migration.behindModules == 0), "\(migration.fixture)")
        }
        #expect(e2ee.olmPlaintext == Array(try Base64.decode(e2eeSidecar.olm.plaintext)))
        #expect(e2ee.megolmPlaintext == Array(try Base64.decode(e2eeSidecar.megolm.plaintext)))
        #expect(e2ee.outboundIndex == e2eeSidecar.outbound.nextIndex)
        #expect(e2ee.outboundMessages == e2eeSidecar.outbound.messages)
        #expect(e2ee.continuedPlaintext == E2EEReadBack.continuation)
        #expect(e2ee.continuedIndex == e2eeSidecar.outbound.nextIndex)
        #expect(e2ee.identityKey == e2eeSidecar.account.identityKey)
        #expect(e2ee.deviceKeys == e2eeSidecar.account.deviceKeys)
        #expect(e2ee.preKeys == e2eeSidecar.preKeys)
        #expect(e2ee.privateKeySecret == e2eeSidecar.privateKey.secret)
        #expect(e2ee.privateKeyPublic == e2eeSidecar.privateKey.publicKey)
        #expect(e2ee.watermark == e2eeSidecar.watermark)
        #expect(account.accessToken == accountSidecar.accessToken)
        #expect(account.refreshToken == accountSidecar.refreshToken)
        #expect(account.generation == accountSidecar.generation)
        #expect(account.authAPI == .legacy)
        #expect(account.refreshState == .idle)
        #expect(account.watermark == accountSidecar.watermark)
        #expect(account.lastAdvance == .commit(try CommitSeq(accountSidecar.watermarkCommit)))
        #expect(account.gate.rawValue == accountSidecar.gate)
        #expect(account.bootstrap == accountSidecar.bootstrap)
        for outcome in newer {
            #expect(outcome.acquisition == .schemaTooNew(outcome.claimed), "\(outcome.module)")
            #expect(outcome.opening == .readOnly(outcome.claimed), "\(outcome.module)")
            #expect(outcome.digestAfter == outcome.digestBefore, "\(outcome.module)")
        }
    }

    /// Writes the fixture of each EI module at this build's version that has none yet; runs only when
    /// `FABRIC_GENERATE_SCHEMA_FIXTURES=1`, and never rewrites an existing (released) fixture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment[SchemaFixtureFiles.generateVariable] == "1"))
    func missingEIFixturesAreGeneratedOnRequest() async throws {
        // Arrange
        let needsE2EE = !SchemaFixtureFiles.exists(E2EEModule.id, E2EEModule.currentVersion)
        let needsAccount = !SchemaFixtureFiles.exists(AccountModule.id, AccountModule.currentVersion)

        // Act
        if needsE2EE {
            try await SchemaFixtureGenerator.generateE2EE()
        }
        if needsAccount {
            try await SchemaFixtureGenerator.generateAccount()
        }

        // Assert
        #expect(SchemaFixtureFiles.exists(E2EEModule.id, E2EEModule.currentVersion))
        #expect(SchemaFixtureFiles.exists(AccountModule.id, AccountModule.currentVersion))
    }
}

/// Every released version of one module.
struct FixtureVersions {
    /// The module.
    let module: SchemaModuleID
    /// This build's version of it.
    let current: SchemaVersion

    /// One case per version from 1 to `current`.
    var all: [FixtureCase] {
        (1...current.value).compactMap { value in
            (try? SchemaVersion(value)).map { FixtureCase(module: module, version: $0, current: current) }
        }
    }
}

/// One fixture file.
struct FixtureCase: Sendable, CustomStringConvertible {
    /// The module.
    let module: SchemaModuleID
    /// The fixture's version.
    let version: SchemaVersion
    /// This build's version of the module.
    let current: SchemaVersion

    /// `<module>-v<n>`.
    var description: String { "\(module.rawValue)-v\(version.value)" }
}

/// What migrating one fixture did.
struct FixtureMigration: Sendable {
    /// The fixture.
    let fixture: FixtureCase
    /// This build's version.
    let current: SchemaVersion
    /// The owner's migration outcome.
    let outcome: MigrationOutcome
    /// The module's catalog version afterwards.
    let versionAfter: Int64
    /// How many of the store's registered modules the fixture lacks or recorded below this build's version: its own
    /// module at an older version, `e2ee` at its first version in an `account` fixture of an earlier release, or a
    /// data-core module (`sync`, ...) a later build moved on. The owner migrates exactly when this is above zero.
    let behindModules: Int

    /// Copies the fixture into a fresh root, acquires it and runs every pending schema step.
    static func run(_ fixture: FixtureCase) async throws -> FixtureMigration {
        let store = try CryptoStore.copyOfFixture(fixture.module, fixture.version)
        var behind = 0
        for module in CryptoStore.moduleTypes {
            let current = try RawFile.integer(
                "SELECT count(*) FROM schema_module WHERE module = '\(module.id.rawValue)' AND version >= \(module.currentVersion.value)",
                on: store.store.paths.store)
            if current == 0 {
                behind += 1
            }
        }
        let writer = try await store.writer()
        let outcome = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer(
            "SELECT version FROM schema_module WHERE module = '\(fixture.module.rawValue)'", on: store.store.paths.store)
        return FixtureMigration(fixture: fixture, current: fixture.current, outcome: outcome, versionAfter: version, behindModules: behind)
    }
}

/// What the migrated `e2ee` fixture yields.
struct E2EEReadBack: Sendable {
    /// The plaintext Fabric's stored Olm session decrypts from vodozemac's reply.
    let olmPlaintext: [UInt8]
    /// The plaintext Fabric's stored inbound Megolm session decrypts from vodozemac's message.
    let megolmPlaintext: [UInt8]
    /// The stored outbound session's next index.
    let outboundIndex: UInt32
    /// The stored outbound session's message count.
    let outboundMessages: Int64
    /// A new message encrypted with the stored outbound session, decrypted from its stored index-0 key.
    let continuedPlaintext: [UInt8]
    /// The index the new message used.
    let continuedIndex: UInt32
    /// The account's identity key, Base64.
    let identityKey: String
    /// The account's device keys, as text.
    let deviceKeys: String
    /// The stored pre-keys.
    let preKeys: [E2EEFixtureSidecar.PreKeySample]
    /// The private key's secret, Base64.
    let privateKeySecret: String
    /// The private key's stored public key, Base64.
    let privateKeyPublic: String
    /// The custody watermark.
    let watermark: UInt64

    /// The plaintext of the continuation message.
    static let continuation = Array("after migration".utf8)

    /// Reads every sample through the repositories, then decrypts.
    static func read(_ store: CryptoStore, sidecar: E2EEFixtureSidecar) async throws -> E2EEReadBack {
        let megolmID = FabricCrypto.MegolmSessionId(signingKey: try Ed25519PublicKey(base64: sidecar.megolm.sessionId))
        let preKeyIDs = try sidecar.preKeys.map { try PreKeyId($0.keyId) }
        let room = try RoomId(sidecar.outbound.roomId)
        let usage = try #require(PrivateKeyUsage(rawValue: sidecar.privateKey.usage))
        let stored = try await CryptoStore.read(try store.readers()) { snapshot throws(StoreFailure) in
            guard case .interned(let roomNid) = try snapshot.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "fixture room missing"))
            }
            return StoredSamples(
                olm: try OlmSessionStore.sessions(with: try lifted { () throws(KeyValidationError) in
                    try Curve25519PublicKey(base64: sidecar.olm.peerIdentity)
                }, in: snapshot).filter { $0.sessionId.value == sidecar.olm.sessionId },
                megolm: try InboundMegolmStore.session(megolmID, in: snapshot),
                outbound: try OutboundMegolmStore.session(for: roomNid, in: snapshot),
                account: try OlmAccountStore.account(in: snapshot),
                preKeys: try preKeyIDs.map { id throws(StoreFailure) in try PreKeyStore.key(id, in: snapshot) },
                privateKey: try PrivateKeyStore.key(usage, in: snapshot),
                binding: try IdentityBindingStore.binding(in: snapshot))
        }
        return try stored.decrypt(sidecar)
    }
}

/// The repository reads of the `e2ee` fixture, before decryption.
struct StoredSamples: Sendable {
    /// The Olm session, alone in the list when found.
    let olm: [StoredOlmSession]
    /// The inbound Megolm session.
    let megolm: InboundSessionLookup
    /// The room's outbound session.
    let outbound: OutboundSessionLookup
    /// The account.
    let account: OlmAccountRead
    /// The pre-keys.
    let preKeys: [PreKeyLookup]
    /// The private key.
    let privateKey: PrivateKeyLookup
    /// The binding.
    let binding: IdentityBindingRead

    /// Decrypts the samples and collects what the assertions compare.
    func decrypt(_ sidecar: E2EEFixtureSidecar) throws -> E2EEReadBack {
        let session = try #require(olm.first)
        guard case .found(let inbound) = megolm, case .found(let outboundSession) = outbound,
            case .found(let storedAccount) = account, case .found(let key) = privateKey,
            case .bound(let storedBinding) = binding
        else {
            throw FixtureReadError.missingSample
        }
        let olmPlaintext = try Olm.decrypt(
            session.state, try OlmCiphertext(type: try OlmMessageType(wire: sidecar.olm.type), base64: sidecar.olm.body))
        let megolmPlaintext = try Megolm.decryptNow(
            inbound.state, try MegolmMessage(base64: sidecar.megolm.body), cache: MegolmRatchetCache())
        let continued = try Megolm.encrypt(outboundSession.state, E2EEReadBack.continuation)
        let ownCopy = try Megolm.inbound(from: outboundSession.initialKey)
        let continuedPlaintext = try Megolm.decryptNow(ownCopy, continued.message, cache: MegolmRatchetCache())
        let preKeySamples = try preKeys.map { lookup -> E2EEFixtureSidecar.PreKeySample in
            guard case .found(let stored) = lookup else {
                throw FixtureReadError.missingSample
            }
            return .init(keyId: stored.record.id.text, kind: stored.record.kind.rawValue, publicKey: stored.privateKey.publicKey.base64)
        }
        return E2EEReadBack(
            olmPlaintext: olmPlaintext.plaintext.revealedForTest, megolmPlaintext: megolmPlaintext.plaintext.revealedForTest,
            outboundIndex: outboundSession.state.nextIndex.value, outboundMessages: outboundSession.messages,
            continuedPlaintext: continuedPlaintext.plaintext.revealedForTest, continuedIndex: continuedPlaintext.index.value,
            identityKey: storedAccount.secrets.identityKey.publicKey.base64,
            deviceKeys: String(decoding: storedAccount.deviceKeys, as: UTF8.self), preKeys: preKeySamples,
            privateKeySecret: Base64.encode(key.material.secret.revealedForTest), privateKeyPublic: Base64.encode(key.publicKey),
            watermark: storedBinding.watermark.value)
    }
}

/// What the migrated `account` fixture yields.
struct AccountReadBack: Sendable {
    /// The opened access token's text.
    let accessToken: String
    /// The opened refresh token's text.
    let refreshToken: String
    /// The credential generation.
    let generation: Int64
    /// The auth API code.
    let authAPI: AuthAPI
    /// The refresh state code.
    let refreshState: RefreshState
    /// The custody watermark.
    let watermark: UInt64
    /// The commit that last advanced it.
    let lastAdvance: WatermarkAdvance
    /// The identity gate.
    let gate: IdentityGateState
    /// The bootstrap rows as `[item, state]` codes.
    let bootstrap: [[Int64]]

    /// Reads the binding through FabricE2EE's repository and the credentials and checklist with raw queries
    /// opened by the module's sealed-column descriptors (FabricAccount's repositories come in a later
    /// package).
    static func read(_ store: CryptoStore) async throws -> AccountReadBack {
        try await CryptoStore.read(try store.readers()) { snapshot throws(StoreFailure) in
            guard case .bound(let binding) = try IdentityBindingStore.binding(in: snapshot),
                let credentials = try snapshot.query(CredentialsQuery.read, NoBindings()).first
            else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "account fixture rows missing"))
            }
            let access = try snapshot.unseal(
                credentials.accessToken, column: AccountSealedColumns.accessToken, rowKey: AccountSealedColumns.credentialsRowKey)
            let refresh = try snapshot.unseal(
                credentials.refreshToken, column: AccountSealedColumns.refreshToken, rowKey: AccountSealedColumns.credentialsRowKey)
            let bootstrap = try snapshot.query(BootstrapQuery.read, NoBindings())
            return AccountReadBack(
                accessToken: String(decoding: access, as: UTF8.self), refreshToken: String(decoding: refresh, as: UTF8.self),
                generation: credentials.generation, authAPI: credentials.authAPI, refreshState: credentials.refreshState,
                watermark: binding.watermark.value, lastAdvance: binding.lastAdvance, gate: binding.gate,
                bootstrap: bootstrap.map { [$0.item.rawValue, $0.state.rawValue] })
        }
    }
}

/// The `account` fixture's credentials row.
struct CredentialsRow: SQLRowDecodable, Sendable {
    /// `generation`.
    let generation: Int64
    /// `auth_api`.
    let authAPI: AuthAPI
    /// `access_token`.
    let accessToken: SealedBlob
    /// `refresh_token`.
    let refreshToken: SealedBlob
    /// `refresh_state`.
    let refreshState: RefreshState

    /// Decodes the columns of `CredentialsQuery`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        generation = try row.int64(0)
        authAPI = try row.code(AuthAPI.self, 1)
        accessToken = try row.sealed(2)
        refreshToken = try row.sealed(3)
        refreshState = try row.code(RefreshState.self, 4)
    }
}

/// Reads the credentials row.
enum CredentialsQuery: StoreQuery {
    /// The read.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = CredentialsRow

    /// The SQL.
    var sql: StaticString {
        "SELECT generation, auth_api, access_token, refresh_token, refresh_state FROM credentials WHERE id = 1"
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// One checklist row.
struct BootstrapRow: SQLRowDecodable, Sendable {
    /// `item`.
    let item: BootstrapItem
    /// `state`.
    let state: BootstrapState

    /// Decodes `item, state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        item = try row.code(BootstrapItem.self, 0)
        state = try row.code(BootstrapState.self, 1)
    }
}

/// Reads the checklist.
enum BootstrapQuery: StoreQuery {
    /// The read.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The rows.
    typealias Row = BootstrapRow

    /// The SQL.
    var sql: StaticString { "SELECT item, state FROM device_bootstrap ORDER BY item" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A fixture copy whose module claims the version after this build's, offered to the owner and the readers.
struct NewerModuleOutcome: Sendable {
    /// The module.
    let module: SchemaModuleID
    /// The version the copy claims.
    let claimed: SchemaVersion
    /// The owner's refusal.
    let acquisition: OwnershipFailure
    /// What opening for reading found.
    let opening: OpeningSummary
    /// The file's digest before the attempts.
    let digestBefore: String
    /// The file's digest after them.
    let digestAfter: String

    /// Copies the module's current fixture, bumps its catalog version, and tries to own and to read it.
    static func attempt(_ module: SchemaModuleID) async throws -> NewerModuleOutcome {
        let current = module == AccountModule.id ? AccountModule.currentVersion : E2EEModule.currentVersion
        let store = try CryptoStore.copyOfFixture(module, current)
        let claimed = try current.next()
        try RawFile.execute(
            "UPDATE schema_module SET version = \(claimed.value) WHERE module = '\(module.rawValue)'", on: store.store.paths.store)
        let before = try RawFile.digest(store.store.paths.store)
        let acquisition: OwnershipFailure
        do {
            _ = try await FileLeaseAcquirer(modules: store.modules).acquire(store.store, as: .app, wait: .immediate)
            throw FixtureReadError.acquiredNewerStore
        } catch let failure as OwnershipFailure {
            acquisition = failure
        }
        let outcome = try StoreOpening.openReaders(
            store.store, modules: store.modules, connections: try ReaderCount(1), profile: .host, sealing: store.keys)
        let after = try RawFile.digest(store.store.paths.store)
        return NewerModuleOutcome(
            module: module, claimed: claimed, acquisition: acquisition, opening: OpeningSummary(outcome), digestBefore: before,
            digestAfter: after)
    }
}

/// A store opening outcome reduced to what the assertions compare.
enum OpeningSummary: Sendable, Equatable {
    /// Readable and writable once owned.
    case readable
    /// Read-only at this version.
    case readOnly(SchemaVersion)
    /// Anything else.
    case other(String)

    /// The summary of `outcome`.
    init(_ outcome: StoreOpenOutcome) {
        switch outcome {
        case .readable: self = .readable
        case .readOnly(_, let version): self = .readOnly(version)
        case .missing, .unreadable, .corrupt, .sealingKeyUnavailable: self = .other(String(describing: outcome))
        }
    }
}

/// Why a fixture read could not finish.
enum FixtureReadError: Error {
    /// A sample the fixture must hold was not found.
    case missingSample
    /// The owner acquired a store whose module is newer than this build.
    case acquiredNewerStore
}

extension CryptoStore {
    /// A fresh root holding a copy of the fixture of `module` at `version`.
    static func copyOfFixture(_ module: SchemaModuleID, _ version: SchemaVersion) throws -> CryptoStore {
        let store = try CryptoStore(rootURL: TestScratch.newFolder(named: "crypto"), creation: .useExisting)
        try FileManager.default.createDirectory(at: store.store.paths.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: SchemaFixtureFiles.store(module, version), to: store.store.paths.store)
        return store
    }
}
