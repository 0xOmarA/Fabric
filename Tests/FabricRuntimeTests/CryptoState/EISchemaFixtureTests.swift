import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricSync
import Foundation
import Testing

/// The checked-in fixtures of the `account` and `e2ee` modules (C7, EI 2.2): every released version
/// migrates to this build's version and its sealed state still decrypts, and a store whose module is newer
/// than this build is refused for writing and left byte-identical.
@Suite(.serialized, .scratchDirectory)
struct EISchemaFixtureTests {
    @Test func theEncryptionModuleIsRefusedWithoutTheAccountModuleBeforeIt() throws {
        let without = AccountSchema.dataCoreModules + [E2EEModule.self]
        let before = AccountSchema.dataCoreModules + [E2EEModule.self, AccountModule.self]
        let production = AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self]

        let missing = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet.accountStore(without)
        }
        let early = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet.accountStore(before)
        }
        let accepted = Result { try SchemaModuleSet.accountStore(production) }

        #expect(missing == .requiredModuleMissing(E2EEModule.id, requires: AccountModule.id))
        #expect(early == .requiredModuleMissing(E2EEModule.id, requires: AccountModule.id))
        #expect(E2EEModule.requires == [AccountModule.id])
        #expect((try? accepted.get()) != nil)
    }

    /// These are immutable archives of prior formats. Verify the same copy that actually
    /// migrated, including its own sealed credentials and sessions.
    @Test(arguments: 1...17)
    func encryptedStore(_ number: Int) async throws {
        let version = try SchemaVersion(Int64(number))
        let store = try await migrate(E2EEModule.self, version: version)
        let sidecar = try JSONDecoder().decode(E2EEFixtureSidecar.self, from: Data(contentsOf: SchemaFixtureFiles.sidecar(E2EEModule.id, version)))
        let e2ee = try await E2EEReadBack.read(store, sidecar: sidecar)
        #expect(e2ee.olmPlaintext == Array(try Base64.decode(sidecar.olm.plaintext)))
        #expect(e2ee.megolmPlaintext == Array(try Base64.decode(sidecar.megolm.plaintext)))
        #expect(e2ee.outboundIndex == sidecar.outbound.nextIndex)
        #expect(e2ee.outboundMessages == sidecar.outbound.messages)
        #expect(e2ee.continuedPlaintext == E2EEReadBack.continuation)
        #expect(e2ee.continuedIndex == sidecar.outbound.nextIndex)
        #expect(e2ee.identityKey == sidecar.account.identityKey)
        #expect(e2ee.deviceKeys == sidecar.account.deviceKeys)
        #expect(e2ee.preKeys == sidecar.preKeys)
        #expect(e2ee.privateKeySecret == sidecar.privateKey.secret)
        #expect(e2ee.privateKeyPublic == sidecar.privateKey.publicKey)
        #expect(e2ee.watermark == sidecar.watermark)
    }

    @Test(arguments: 1...4)
    func accountStore(_ number: Int) async throws {
        let version = try SchemaVersion(Int64(number))
        let store = try await migrate(AccountModule.self, version: version)
        let sidecar = try JSONDecoder().decode(AccountFixtureSidecar.self, from: Data(contentsOf: SchemaFixtureFiles.sidecar(AccountModule.id, version)))
        let account = try await AccountReadBack.read(store)
        #expect(account.accessToken == sidecar.accessToken)
        #expect(account.refreshToken == sidecar.refreshToken)
        #expect(account.generation == sidecar.generation)
        #expect(account.authAPI == .legacy)
        #expect(account.refreshState == .idle)
        #expect(account.watermark == sidecar.watermark)
        #expect(account.lastAdvance == .commit(try CommitSeq(sidecar.watermarkCommit)))
        #expect(account.gate.rawValue == sidecar.gate)
        #expect(account.bootstrap == sidecar.bootstrap)
    }

    private func migrate(_ module: any SchemaModule.Type, version: SchemaVersion) async throws -> CryptoStore {
        let store = try CryptoStore.copyOfFixture(module.id, version)
        let file = store.store.paths.store
        let recorded = "SELECT version FROM schema_module WHERE module = '\(module.id.rawValue)'"
        #expect(try RawFile.integer(recorded, on: file) == version.value)
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: .random(), context: CryptoStore.context)
        let unchanged = try await writer.runPendingMigrations(store.modules, trace: .random(), context: CryptoStore.context)
        await writer.release()
        #expect(unchanged.isEmpty)
        #expect(try RawFile.integer(recorded, on: file) == module.currentVersion.value)
        let fresh = try await CryptoStore.fresh()
        let expected = try SchemaObjects.read(fresh.store.paths.store)
        let migrated = try SchemaObjects.read(file)
        let drift = Set(expected.keys).union(migrated.keys).filter { expected[$0] != migrated[$0] }
        #expect(drift.isEmpty, "\(drift.sorted())")
        return store
    }

    @Test func newerStoresStayReadOnlyAndUnchanged() async throws {
        for module in [AccountModule.id, E2EEModule.id] {
            let outcome = try await NewerModuleOutcome.attempt(module)
            #expect(outcome.acquisition == .schemaTooNew(outcome.claimed), "\(outcome.module)")
            #expect(outcome.opening == .readOnly(outcome.claimed), "\(outcome.module)")
            #expect(outcome.digestAfter == outcome.digestBefore, "\(outcome.module)")
        }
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
    let megolm: InboundSessionLookup
    /// The room's outbound session.
    let outbound: OutboundSessionLookup
    let account: OlmAccountRead
    let preKeys: [PreKeyLookup]
    let privateKey: PrivateKeyLookup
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
    let authAPI: AuthAPI
    let refreshState: RefreshState
    /// The custody watermark.
    let watermark: UInt64
    /// The commit that last advanced it.
    let lastAdvance: WatermarkAdvance
    let gate: IdentityGateState
    /// The bootstrap rows as `[item, state]` codes.
    let bootstrap: [[Int64]]

    /// Reads the binding through FabricE2EE's repository and the credentials and checklist with raw queries
    /// opened by the module's sealed-column descriptors (FabricAccount's repositories come in a later
    /// package).
    static func read(_ store: CryptoStore) async throws -> AccountReadBack {
        try await CryptoStore.read(try store.readers()) { snapshot throws(StoreFailure) in
            guard case .bound(let binding) = try IdentityBindingStore.binding(in: snapshot),
                let credentials = try snapshot.query(credentialsQuery, NoBindings()).first
            else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "account fixture rows missing"))
            }
            let access = try snapshot.unseal(
                credentials.accessToken, column: AccountSealedColumns.accessToken, rowKey: AccountSealedColumns.credentialsRowKey)
            let refresh = try snapshot.unseal(
                credentials.refreshToken, column: AccountSealedColumns.refreshToken, rowKey: AccountSealedColumns.credentialsRowKey)
            let bootstrap = try snapshot.query(bootstrapQuery, NoBindings())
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
/// The read.
private let credentialsQuery: some StoreQuery<NoBindings, CredentialsRow> = AccountModule.query(
    "SELECT generation, auth_api, access_token, refresh_token, refresh_state FROM credentials WHERE id = 1"
)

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
/// The read.
private let bootstrapQuery: some StoreQuery<NoBindings, BootstrapRow> = AccountModule.query(
    "SELECT item, state FROM device_bootstrap ORDER BY item"
)

/// A fixture copy whose module claims the version after this build's, offered to the owner and the readers.
struct NewerModuleOutcome: Sendable {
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
        let store = try await CryptoStore.fresh()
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
        let store = try CryptoStore(rootURL: TestScratch.newFolder(named: "crypto"))
        try FileManager.default.createDirectory(at: store.store.paths.directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: SchemaFixtureFiles.store(module, version), to: store.store.paths.store)
        return store
    }
}
