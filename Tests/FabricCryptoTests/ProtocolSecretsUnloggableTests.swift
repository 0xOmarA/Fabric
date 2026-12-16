import FabricCore
import FabricCrypto
import FabricTestTime
import Foundation
import Testing

/// The secret-bearing types of the SAS, secret-storage, backup, attachment and export code print nothing of
/// their contents (backbone 7.3, EI E10, C63). Weaker oracle: Swift's own printing paths are the
/// counterpart; `scripts/check-unloggable.sh` covers the compile-time half once the types are in its table.
struct ProtocolSecretsUnloggableTests {
    /// Every rendering of a secret-storage key, a backup key, a SAS secret, an attachment key (alone and
    /// inside its encryption) and a verified export shows type names only, never the Base64, URL-safe
    /// Base64, hexadecimal or recovery-key form of a secret.
    @Test func protocolSecretsRenderOnlyTheirTypeNames() throws {
        // Arrange
        var generator = SplitMix64(seed: 0x10_6001)
        let storageKey = SecretStorageKey.generate(using: &generator)
        let backupKey = try BackupPrivateKey.generate(using: &generator)
        let sasSecret = try Sas.establish(try Curve25519PrivateKey.generate(using: &generator), try Curve25519PrivateKey.generate(using: &generator).publicKey)
        var encryptor = try AttachmentEncryptor(using: &generator)
        _ = try encryptor.encrypt([1, 2, 3])
        let attachment = encryptor.finish()
        var writer = try KeyExportWriter(passphrase: Passphrase("p"), rounds: 10, using: &generator)
        var verifier = KeyExportVerifier(passphrase: Passphrase("p"))
        try verifier.consume(try writer.finish())
        let verified = try verifier.finish()
        let secrets = [storageKey.secret.revealed, backupKey.key.secret.revealed]
        let texts = secrets.flatMap { [Base64.encode($0), Hex.string($0)] }
            + [attachment.key.revealJWKKey(), storageKey.recoveryKey.revealForRecovery(), backupKey.representation.revealForRecovery()]
        let values: [Any] = [storageKey, backupKey, sasSecret, attachment.key, attachment, verified]

        // Act
        let rendered = values.flatMap { value -> [String] in
            var dumped = ""
            dump(value, to: &dumped)
            return [String(describing: value), "\(value)", String(reflecting: value), dumped]
        }.joined(separator: "\n")

        // Assert
        #expect(rendered.contains("AttachmentKey"))
        #expect(texts.allSatisfy { !rendered.contains($0) && !rendered.contains(String($0.prefix(12))) })
        #expect(!rendered.contains(secrets[0].prefix(4).map(String.init).joined(separator: ", ")))
    }
}
