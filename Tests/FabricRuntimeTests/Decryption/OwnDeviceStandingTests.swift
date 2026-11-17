import FabricCore
import FabricCrypto
import FabricProtocol
@testable import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// Which own devices may receive keys and secrets (`OwnTrustedDevices.standing`, EI 1.14, 1.22, 1.26): the one rule that
/// answering key requests, answering secret requests, accepting forwarded keys and trusting a backup signature all ask
/// (third test audit A6). A signature that is present but forged, a self-signing key the master did not sign, and a
/// device the server stopped listing each leave the device untrusted. This Mac holds the master private key in every
/// case, so a properly signed device is trusted under any rule of whose master keys count (held or verified).
@Suite(.scratchDirectory)
struct OwnDeviceStandingTests {
    /// A device whose signature under the self-signing key's ID was made by another key is untrusted, beside a properly
    /// cross-signed device that is trusted.
    @Test func aForgedCrossSignatureIsNoCrossSignature() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let forger = try Ed25519PrivateKey.generate()
        let devices = [
            try identity.deviceKeys(try DeviceId("SIGNED"), secrets: try OlmAccountSecrets.generate(), crossSigned: true),
            try identity.deviceKeys(try DeviceId("FORGED"), secrets: try OlmAccountSecrets.generate(), crossSigned: true, forgedBy: forger),
        ]
        try await Self.install(identity, devices, in: unit)

        // Act
        let standings = try await Self.standings(of: ["SIGNED", "FORGED"], in: unit)

        // Assert
        #expect(standings == [.trusted, .untrusted])
    }

    /// A self-signing key whose signature under the master key's ID was made by another key signs nothing: the device it
    /// signed is untrusted.
    @Test func aSelfSigningKeyTheMasterDidNotSignVouchesForNoDevice() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let device = try identity.deviceKeys(try DeviceId("SIGNED"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let forger = try Ed25519PrivateKey.generate()
        try await Self.install(identity, [device], selfSigningSignedBy: forger, in: unit)

        // Act
        let standings = try await Self.standings(of: ["SIGNED"], in: unit)

        // Assert
        #expect(standings == [.untrusted])
    }

    /// A cross-signed device the server stopped listing (deleted) is untrusted from that query on.
    @Test func aDeletedOwnDeviceIsUntrusted() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let own = unit.unit.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let devices = [
            try identity.deviceKeys(try DeviceId("KEPT"), secrets: try OlmAccountSecrets.generate(), crossSigned: true),
            try identity.deviceKeys(try DeviceId("GONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true),
        ]
        try await Self.install(identity, devices, in: unit)
        let before = try await Self.standings(of: ["KEPT", "GONE"], in: unit)

        // Act
        let kept: Set<DeviceId> = [try DeviceId("KEPT")]
        try await unit.write { txn throws(StoreFailure) in
            _ = try DeviceStore.markUnlisted(own.user, user: try txn.intern(own.user), keeping: kept, in: &txn)
        }
        let after = try await Self.standings(of: ["KEPT", "GONE"], in: unit)

        // Assert
        #expect(before == [.trusted, .trusted])
        #expect(after == [.trusted, .untrusted])
    }

    /// Installs `identity` with `devices`, and stores its master private key as this Mac's own.
    /// With `selfSigningSignedBy`, the self-signing key's signature by the master is made by that other key.
    static func install(
        _ identity: UnitCrossSigning, _ devices: [DeviceKeysObject], selfSigningSignedBy forger: Ed25519PrivateKey? = nil, in unit: DecryptionUnit
    ) async throws {
        let material = try PrivateKeyMaterial(identity.master.seed)
        let publicKey = identity.master.publicKey.bytes
        try await unit.write { txn throws(StoreFailure) in
            try identity.install(devices, selfSigningSignedBy: forger, in: &txn)
            try PrivateKeyStore.store(material, as: .master, publicKey: publicKey, source: .generatedHere, in: &txn)
        }
    }

    /// The standing of each of `devices` of the unit's own user.
    static func standings(of devices: [String], in unit: DecryptionUnit) async throws -> [OwnDeviceStanding] {
        let own = unit.unit.own
        let ids = try devices.map { try DeviceId($0) }
        return try await unit.read { snapshot throws(StoreFailure) -> [OwnDeviceStanding] in
            guard case .interned(let nid) = try snapshot.lookup(own.user) else {
                return []
            }
            var standings: [OwnDeviceStanding] = []
            for id in ids {
                guard case .found(let stored) = try DeviceStore.device(id, of: nid, in: snapshot) else {
                    continue
                }
                standings.append(try OwnTrustedDevices.standing(of: stored, owner: own, in: snapshot))
            }
            return standings
        }
    }
}
