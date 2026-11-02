import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import Foundation

/// Writes the fixtures of `SchemaFixtureFiles` for this build's versions of `account` and `e2ee`.
///
/// Runs only on request (`FABRIC_GENERATE_SCHEMA_FIXTURES=1`) and only for a version that has no fixture
/// yet. The `e2ee` fixture's peer side is vodozemac: Fabric establishes an Olm session with a vodozemac
/// account and stores it, vodozemac encrypts a reply over it, and a vodozemac group session provides the
/// inbound Megolm session and a message encrypted with it.
enum SchemaFixtureGenerator {
    /// The plaintext of the vodozemac Olm reply.
    static let olmPlaintext = Array("fixture olm reply".utf8)
    /// The plaintext of the vodozemac Megolm message.
    static let megolmPlaintext = Array("fixture megolm message".utf8)
    /// The room of the fixture's sessions.
    static let roomID = "!fixture:example.org"

    /// Generates the `e2ee` fixture into the fixtures folder.
    static func generateE2EE() async throws {
        let oracle = try VodozemacOracle.start()
        defer { oracle.stop() }
        let fixture = try CryptoStore.created()
        let writer = try await fixture.writer()
        let secrets = try OlmAccountSecrets.generate()
        let deviceKeys = "{\"fixture\":\"device keys\"}"

        let peer = try oracle.send("account_new", ["one_time_keys": 1])
        let peerIdentity = try Curve25519PublicKey(base64: try text(peer, "identity_key"))
        let peerClaimed = try Ed25519PublicKey(base64: try text(peer, "ed25519_key"))
        let peerOneTime = try Curve25519PublicKey(base64: try strings(peer, "one_time_keys")[0])
        let outboundOlm = try Olm.createOutbound(secrets, peerIdentity: peerIdentity, peerOneTimeKey: peerOneTime)
        let first = try Olm.encrypt(outboundOlm, Array("fixture olm hello".utf8))
        let inbound = try oracle.send(
            "session_inbound",
            ["account": try integer(peer, "account"), "identity_key": secrets.identityKey.publicKey.base64, "body": first.message.base64])
        let reply = try oracle.send(
            "session_encrypt", ["session": try integer(inbound, "session"), "plaintext": Base64.encode(olmPlaintext)])

        let group = try oracle.send("group_new", [:])
        let groupMessage = try oracle.send(
            "group_encrypt", ["group": try integer(group, "group"), "plaintext": Base64.encode(megolmPlaintext)])
        let inboundMegolm = try Megolm.inbound(from: try MegolmSessionKey(base64: try text(group, "session_key")))

        let outboundMegolm = try Megolm.newOutbound()
        let initialKey = try Megolm.sessionKey(outboundMegolm)
        let advanced = try Megolm.encrypt(outboundMegolm, Array("fixture outbound".utf8)).successor
        let rotation = try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)
        let oneTime = try Curve25519PrivateKey.generate()
        let fallback = try Curve25519PrivateKey.generate()
        let privateBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let privateMaterial = try PrivateKeyMaterial(SecretBytes(privateBytes))
        let room = try RoomId(roomID)
        let user = try UserId("@fixture:example.org")

        let seeded = try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try RawBinding.insert(in: &txn)
            let roomNid = try txn.intern(room)
            let userNid = try txn.intern(user)
            try OlmAccountStore.create(NewOlmAccount(secrets: secrets, deviceKeys: Array(deviceKeys.utf8)), in: &txn)
            let ids = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(2) }, in: &txn).ids
            let batch = IntentID.random()
            _ = try PreKeyStore.insert(
                [
                    NewPreKey(id: ids[0], kind: .oneTime, privateKey: oneTime, signedJSON: Array("{\"key\":1}".utf8)),
                    NewPreKey(id: ids[1], kind: .fallback, privateKey: fallback, signedJSON: Array("{\"key\":2}".utf8)),
                ], batch: batch, in: &txn)
            try PreKeyStore.markPublished(batch: batch, now: ServerInstant(milliseconds: 1_700_000_000_000), in: &txn)
            _ = try OlmSessionStore.insertOutbound(first.successor, peer: peerIdentity, in: &txn)
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: inboundMegolm, room: roomNid,
                    sender: InboundSender(curve: peerIdentity, user: userNid, claimedEd25519: peerClaimed),
                    provenance: StoredProvenance(kind: .direct, payload: ProvenancePayload(bytes: Array("fixture".utf8))),
                    sharedHistory: .notShared),
                in: &txn)
            _ = try OutboundMegolmStore.create(
                NewOutboundSession(
                    room: roomNid, state: outboundMegolm, initialKey: initialKey,
                    createdAt: ServerInstant(milliseconds: 1_700_000_000_000), rotation: rotation, sharedHistory: .shared),
                in: &txn)
            let watermark = try OutboundMegolmStore.storeEncrypted(advanced, room: roomNid, in: &txn)
            try PrivateKeyStore.store(privateMaterial, as: .selfSigning, publicKey: [7, 7], source: .secretStorage, in: &txn)
            return SeededKeys(ids: ids, watermark: watermark)
        }.value
        await writer.release()

        let sidecar = E2EEFixtureSidecar(
            sealingKeyLabel: FixtureSealingKey.label,
            account: .init(identityKey: secrets.identityKey.publicKey.base64, deviceKeys: deviceKeys),
            olm: .init(
                sessionId: first.successor.sessionId.value, peerIdentity: peerIdentity.base64,
                type: try integer(reply, "type"), body: try text(reply, "body"), plaintext: Base64.encode(olmPlaintext)),
            megolm: .init(
                sessionId: inboundMegolm.sessionId.value, body: try text(groupMessage, "body"),
                plaintext: Base64.encode(megolmPlaintext)),
            outbound: .init(roomId: roomID, sessionId: outboundMegolm.sessionId.value, nextIndex: 1, messages: 1),
            preKeys: [
                .init(keyId: seeded.ids[0].text, kind: PreKeyKind.oneTime.rawValue, publicKey: oneTime.publicKey.base64),
                .init(keyId: seeded.ids[1].text, kind: PreKeyKind.fallback.rawValue, publicKey: fallback.publicKey.base64),
            ],
            privateKey: .init(usage: PrivateKeyUsage.selfSigning.rawValue, secret: Base64.encode(privateBytes), publicKey: Base64.encode([7, 7])),
            watermark: seeded.watermark.value)
        try publish(fixture, as: E2EEModule.id, version: E2EEModule.currentVersion, sidecar: sidecar)
    }

    /// Generates the `account` fixture into the fixtures folder.
    static func generateAccount() async throws {
        let fixture = try CryptoStore.created()
        let writer = try await fixture.writer()
        let sidecar = AccountFixtureSidecar(
            sealingKeyLabel: FixtureSealingKey.label, accessToken: "syt_fixture_access_token",
            refreshToken: "syr_fixture_refresh_token", generation: 2, watermark: 5, watermarkCommit: 3,
            gate: IdentityGateState.pending.rawValue,
            bootstrap: [
                [BootstrapItem.deviceKeysPublished.rawValue, BootstrapState.done.rawValue],
                [BootstrapItem.backupDecided.rawValue, BootstrapState.declined.rawValue],
            ])
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try txn.execute(AccountFixtureRows.binding, NoBindings(), effect: .bookkeeping)
            let access = try txn.seal(
                Array(sidecar.accessToken.utf8), column: AccountSealedColumns.accessToken,
                rowKey: AccountSealedColumns.credentialsRowKey)
            let refresh = try txn.seal(
                Array(sidecar.refreshToken.utf8), column: AccountSealedColumns.refreshToken,
                rowKey: AccountSealedColumns.credentialsRowKey)
            try txn.execute(AccountFixtureCredentials.insert, Parameters(access.bytes, refresh.bytes), effect: .bookkeeping)
            try txn.execute(AccountFixtureRows.bootstrap, NoBindings(), effect: .bookkeeping)
        }
        await writer.release()
        try publish(fixture, as: AccountModule.id, version: AccountModule.currentVersion, sidecar: sidecar)
    }

    /// Checkpoints the store and copies it with its sidecar into the fixtures folder.
    private static func publish<Sidecar: Encodable>(
        _ fixture: CryptoStore, as module: SchemaModuleID, version: SchemaVersion, sidecar: Sidecar
    ) throws {
        try RawFile.execute("PRAGMA wal_checkpoint(TRUNCATE)", on: fixture.store.paths.store)
        try FileManager.default.copyItem(at: fixture.store.paths.store, to: SchemaFixtureFiles.store(module, version))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(sidecar).write(to: SchemaFixtureFiles.sidecar(module, version))
    }

    /// A text member of an oracle result.
    private static func text(_ result: [String: Any], _ key: String) throws -> String {
        guard let value = result[key] as? String else {
            throw OracleError.failed(key, "\(result)")
        }
        return value
    }

    /// An integer member of an oracle result.
    private static func integer(_ result: [String: Any], _ key: String) throws -> Int {
        guard let value = result[key] as? Int else {
            throw OracleError.failed(key, "\(result)")
        }
        return value
    }

    /// A text array member of an oracle result.
    private static func strings(_ result: [String: Any], _ key: String) throws -> [String] {
        guard let value = result[key] as? [String], !value.isEmpty else {
            throw OracleError.failed(key, "\(result)")
        }
        return value
    }
}

/// The key IDs and watermark the `e2ee` seeding produced.
struct SeededKeys: Sendable {
    /// The pre-key IDs.
    let ids: [PreKeyId]
    /// The watermark after the last outbound write.
    let watermark: CustodyWatermark
}

/// The literal `account` fixture rows.
enum AccountFixtureRows: StoreStatement {
    /// The identity binding at watermark 5, advanced last by commit 3, with a pending gate.
    case binding
    /// Two bootstrap items.
    case bootstrap

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .binding:
            """
            INSERT INTO identity_binding
              (id, store_id, user_nid, device_id, host_uuid, key_check, watermark, watermark_commit, boot_session, gate,
               device_since, created_build)
            VALUES (1, randomblob(16), 1, 'FIXTUREDEV', randomblob(16), randomblob(32), 5, 3, randomblob(16), 1,
                    1700000000000, 1)
            """
        case .bootstrap:
            "INSERT INTO device_bootstrap (item, state, intent_id) VALUES (1, 2, NULL), (4, 3, NULL)"
        }
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// The `account` fixture's credentials row.
enum AccountFixtureCredentials: StoreStatement {
    /// Generation 2, legacy API, idle refresh, refresh due and expiry instants.
    case insert

    /// Sealed access and refresh tokens.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO credentials
          (id, generation, auth_api, access_token, refresh_token, oauth_session, refresh_state, refresh_due_at, expires_at)
        VALUES (1, 2, 1, ?, ?, NULL, 1, 1700000300000, 1700000600000)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}
