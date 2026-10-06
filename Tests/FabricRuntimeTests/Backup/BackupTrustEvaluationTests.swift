import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// The backup trust function (EI 1.27, backup report mode 6): signatures by the trusted master key or by a
/// cross-signed own device, a held key that derives the public key, and nothing else.
@Suite(.scratchDirectory)
struct BackupTrustEvaluationTests {
    /// The own user of these tests.
    static let user = "@alice:fabric.test"

    /// A version signed by the own master key, which this device trusts because it holds the master private
    /// key, is `signedByMaster`.
    @Test func masterSignatureWithHeldMasterKeyIsSignedByMaster() async throws {
        // Arrange
        let fixture = try await TrustFixture.make()
        let version = try fixture.version(signedBy: [TrustSigner(key: fixture.identity.master, id: fixture.identity.master.publicKey.base64)])
        try await fixture.holdMaster()

        // Act
        let trust = try await fixture.evaluate(version)

        // Assert
        #expect(trust == .signedByMaster)
    }

    /// A version signed by another own device cross-signed by the current self-signing key is
    /// `signedByVerifiedOwnDevice`, without any private key held.
    @Test func crossSignedOwnDeviceSignatureIsSignedByVerifiedOwnDevice() async throws {
        // Arrange
        let fixture = try await TrustFixture.make()
        let version = try fixture.version(signedBy: [TrustSigner(key: fixture.trustedDevice.signingKey, id: "TRUSTED")])

        // Act
        let trust = try await fixture.evaluate(version)

        // Assert
        #expect(trust == .signedByVerifiedOwnDevice)
    }

    /// Signatures by an uncross-signed own device and by the master key this device does not trust are ignored:
    /// without a held key the version is untrusted.
    @Test func untrustedSignersLeaveVersionUntrusted() async throws {
        // Arrange
        let fixture = try await TrustFixture.make()
        let version = try fixture.version(signedBy: [
            TrustSigner(key: fixture.untrustedDevice.signingKey, id: "UNTRUSTED"),
            TrustSigner(key: fixture.identity.master, id: fixture.identity.master.publicKey.base64),
        ])

        // Act
        let trust = try await fixture.evaluate(version)

        // Assert
        #expect(trust == .untrusted(.noTrustedSignatureOrKey))
    }

    /// An unsigned version whose public key the held backup key derives is `keyMatchesTrustedKey` with the key's
    /// source.
    @Test func heldMatchingKeyIsKeyMatchesTrustedKey() async throws {
        // Arrange
        let fixture = try await TrustFixture.make()
        let version = try fixture.version(signedBy: [])
        try await fixture.holdBackupKey(source: .secretShare)

        // Act
        let trust = try await fixture.evaluate(version)

        // Assert
        #expect(trust == .keyMatchesTrustedKey(.secretShare))
    }

    /// A `public_key` that is not a Curve25519 key is `malformedAuthData`, and another algorithm is
    /// `unsupportedAlgorithm`, whatever key is held.
    @Test func malformedKeyAndOtherAlgorithmAreUntrusted() async throws {
        // Arrange
        let fixture = try await TrustFixture.make()
        try await fixture.holdBackupKey(source: .userEntry)
        let malformed = try BackupUnitStore.version("1", publicKey: "not a key")
        let matching = try fixture.version(signedBy: [])

        // Act
        let malformedTrust = try await fixture.evaluate(malformed)
        let otherAlgorithm = try await fixture.evaluate(matching, algorithm: "m.megolm_backup.v2")

        // Assert
        #expect(malformedTrust == .untrusted(.malformedAuthData))
        #expect(otherAlgorithm == .untrusted(.unsupportedAlgorithm))
    }
}

/// One signer of an `auth_data`.
private struct TrustSigner {
    /// Its key.
    let key: Ed25519PrivateKey
    /// The identifier of its key ID (`ed25519:<id>`).
    let id: String
}

/// A bound store with alice's identity, a cross-signed and an uncross-signed device of hers, and a backup key.
private struct TrustFixture {
    /// The store.
    let bound: BoundStore
    /// Alice's identity.
    let identity: UnitCrossSigning
    /// A device cross-signed by her self-signing key.
    let trustedDevice: OlmAccountSecrets
    /// A device she did not cross-sign.
    let untrustedDevice: OlmAccountSecrets
    /// The backup key.
    let key: BackupPrivateKey
    /// This device.
    let own: OwnDevice

    /// The fixture with everything installed.
    static func make() async throws -> TrustFixture {
        let bound = try await CryptoStore.bound()
        let user = try UserId(BackupTrustEvaluationTests.user)
        let identity = try UnitCrossSigning.create(for: user)
        let trusted = try OlmAccountSecrets.generate()
        let untrusted = try OlmAccountSecrets.generate()
        let devices = [
            try identity.deviceKeys(try DeviceId("TRUSTED"), secrets: trusted, crossSigned: true),
            try identity.deviceKeys(try DeviceId("UNTRUSTED"), secrets: untrusted, crossSigned: false),
        ]
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try identity.install(devices, in: &txn) }
        return TrustFixture(
            bound: bound, identity: identity, trustedDevice: trusted, untrustedDevice: untrusted, key: try BackupPrivateKey.generate(),
            own: OwnDevice(user: user, device: try DeviceId("THISDEVICE"), account: try AccountKey("fedcba9876543210fedcba9876543210")))
    }

    /// A version of the backup key's public key, signed by `signers` over its canonical form.
    func version(signedBy signers: [TrustSigner]) throws -> KnownBackupVersion {
        let unsigned = BackupAuthData(publicKey: key.publicKey.base64)
        let covered = try unsigned.signedBytes()
        let entries = try signers.map { KeyMapEntry(id: KeyID(algorithm: .ed25519, identifier: $0.id), value: try $0.key.sign(covered).base64) }
        let signed = BackupAuthData(
            publicKey: key.publicKey.base64,
            signatures: Signatures(signers: entries.isEmpty ? [] : [SignaturesBySigner(userId: own.user, signatures: KeyMap(entries: entries))]))
        return try KnownBackupVersion(version: try BackupVersion("1"), rawAuthData: signed.jsonValue().encoded())
    }

    /// Stores the master private key, so this device trusts the published master key.
    func holdMaster() async throws {
        let material = try PrivateKeyMaterial(identity.master.seed)
        let publicKey = identity.master.publicKey.bytes
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .master, publicKey: publicKey, source: .secretShare, in: &txn)
        }
    }

    /// Stores the backup key as obtained from `source`.
    func holdBackupKey(source: KeySource) async throws {
        let material = try PrivateKeyMaterial(key.key.secret)
        let publicKey = key.publicKey.bytes
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: publicKey, source: source, in: &txn)
        }
    }

    /// The trust of `version` under `algorithm`.
    func evaluate(_ version: KnownBackupVersion, algorithm: String = BackupTrustEvaluation.algorithm) async throws -> BackupTrust {
        let own = self.own
        return try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try BackupTrustEvaluation.evaluate(version, algorithm: algorithm, own: own, in: txn)
        }
    }
}
