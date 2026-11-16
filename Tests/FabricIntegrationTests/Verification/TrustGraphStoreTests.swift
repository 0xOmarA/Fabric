import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The trust graph and identity pins over an account store fed with `/keys/query` answers (EI 1.14, 1.23):
/// pins written on first sight and on change by the query application, user and device trust and the own
/// identity state computed at read time. The key objects are signed in the test over canonical JSON (weaker
/// oracle: no server); the server path of the same rules is `IdentityPinIntegrationTests`.
@Suite(.scratchDirectory)
struct TrustGraphStoreTests {
    /// The first master key seen is pinned; a new one shows as an unacknowledged change until acknowledged; a
    /// verified key that changes shows the stronger warning; an identity that disappears and comes back with
    /// another key still shows the change.
    @Test func pinsFollowFirstSightChangesAcknowledgementAndReturn() async throws {
        // Arrange
        let store = try await E2EEStore.create(account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let own = try UserId("@alice:fabric.test")
        let bob = try UserId("@bob:fabric.test")
        let first = try TestIdentity(user: bob)
        let second = try TestIdentity(user: bob)
        let third = try TestIdentity(user: bob)
        let read: @Sendable () async throws -> UserIdentityState = {
            try await store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: bob, in: txn) }
        }

        // Act
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [first], own: own), to: [bob], in: store)
        let pinned = try await read()
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [second], own: own), to: [bob], in: store)
        let changed = try await read()
        try await store.write { txn throws(StoreFailure) in try IdentityPins.acknowledge(bob, in: &txn) }
        let acknowledged = try await read()
        let verified = try await store.write { txn throws(StoreFailure) in try IdentityPins.markVerified(bob, master: second.master.publicKey, in: &txn) }
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [], own: own), to: [bob], in: store)
        let gone = try await read()
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [third], own: own), to: [bob], in: store)
        let returned = try await read()

        // Assert
        #expect(pinned == .pinned)
        #expect(changed == .changedUnacknowledged)
        #expect(acknowledged == .pinned)
        #expect(verified == .written)
        #expect(gone == .noIdentity)
        #expect(returned == .verifiedThenChanged)
    }

    /// Device trust follows the owner's cross-signing and pin: signed by a pinned identity, then verified;
    /// unsigned; a legacy user without identity; an unknown device; and every device of an owner whose
    /// identity changed.
    @Test func deviceTrustFollowsCrossSigningAndPins() async throws {
        // Arrange
        let store = try await E2EEStore.create(account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let bob = try UserId("@bob:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let identity = try TestIdentity(user: bob)
        let signed = try DeviceId("SIGNED")
        let unsigned = try DeviceId("UNSIGNED")
        let legacy = try DeviceId("LEGACY")
        let devices: [UserId: [DeviceId: JSONValue]] = [
            bob: [
                signed: try KeysResponse.device(signed, of: bob, key: try Ed25519PrivateKey.generate(), curve: try Curve25519PrivateKey.generate(), signedBy: identity.selfSigning),
                unsigned: try KeysResponse.device(unsigned, of: bob, key: try Ed25519PrivateKey.generate(), curve: try Curve25519PrivateKey.generate(), signedBy: nil),
            ],
            carol: [legacy: try KeysResponse.device(legacy, of: carol, key: try Ed25519PrivateKey.generate(), curve: try Curve25519PrivateKey.generate(), signedBy: nil)],
        ]
        try await KeysResponse.apply(try KeysResponse.result(devices: devices, identities: [identity], own: own.user), to: [bob, carol], in: store)
        let trust: @Sendable (UserId, DeviceId) async throws -> DeviceTrust = { user, device in
            try await store.read { txn throws(StoreFailure) in try TrustGraph.deviceTrust(of: user, device: device, own: own, in: txn) }
        }

        // Act
        let pinnedSigned = try await trust(bob, signed)
        let unsignedTrust = try await trust(bob, unsigned)
        let legacyTrust = try await trust(carol, legacy)
        let unknownTrust = try await trust(bob, try DeviceId("NOSUCH"))
        try await store.write { txn throws(StoreFailure) in try IdentityPins.markVerified(bob, master: identity.master.publicKey, in: &txn) }
        let verifiedSigned = try await trust(bob, signed)
        try await KeysResponse.apply(
            try KeysResponse.result(devices: devices, identities: [try TestIdentity(user: bob)], own: own.user), to: [bob], in: store)
        let afterReset = try await trust(bob, signed)

        // Assert
        #expect(pinnedSigned == .crossSignedUnverifiedUser)
        #expect(unsignedTrust == .notCrossSigned)
        #expect(legacyTrust == .identitylessDevice)
        #expect(unknownTrust == .unknown)
        #expect(verifiedSigned == .verified)
        #expect(afterReset == .ownerIdentityChanged)
    }

    /// A published own master key whose private half this store holds is this Mac's own (an upload whose confirming read
    /// lagged, EI 1.28 step 3): the pin moves to it `verified` and the own identity reads no change; a master key the
    /// store does not hold, published next, is a change as before.
    @Test func aPublishedMasterThisMacHoldsIsPinnedVerifiedAndAnyOtherIsAChange() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: account)
        let first = try TestIdentity(user: own.user)
        let ours = try TestIdentity(user: own.user)
        let foreign = try TestIdentity(user: own.user)
        let user = own.user
        let pin: @Sendable () async throws -> StoredPin? = {
            try await store.read { txn throws(StoreFailure) -> StoredPin? in
                guard case .interned(let nid) = try txn.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: txn) else {
                    return nil
                }
                return pin
            }
        }
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [first], own: user), to: [user], in: store)
        let firstMaster = first.master.publicKey
        try await store.write { txn throws(StoreFailure) in _ = try IdentityPins.markVerified(user, master: firstMaster, in: &txn) }
        let material = try PrivateKeyMaterial(ours.master.seed)
        let oursPublic = ours.master.publicKey.bytes
        try await store.write { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .master, publicKey: oursPublic, source: .generatedHere, in: &txn)
        }

        // Act
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [ours], own: user), to: [user], in: store)
        let afterOurs = try await pin()
        let identity = try await store.read { txn throws(StoreFailure) in
            try TrustGraph.ownIdentity(of: own, secretStorage: .loaded(.configured), in: txn)
        }
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [foreign], own: user), to: [user], in: store)
        let afterForeign = try await pin()

        // Assert
        #expect(afterOurs == StoredPin(masterKey: oursPublic, state: .verified, previousKey: nil))
        if case .identityChanged = identity {
            Issue.record("this Mac's own master key reads as an identity change")
        }
        #expect(afterForeign == StoredPin(masterKey: foreign.master.publicKey.bytes, state: .verifiedThenChanged, previousKey: oursPublic))
    }

    /// The own identity state stays `loading` until the own list and the secret-storage data are loaded, then
    /// reports no identity, then an unverified device with the other signed device as verifier and recovery set
    /// up; this device signed and holding the self-signing key is still unverified (the published master key could sign
    /// that key without being this account's, C64), and it is verified once this Mac records the master key as verified.
    @Test func ownIdentityLoadsThenOffersVerifiersThenVerifies() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"), account: account)
        let other = try DeviceId("OTHERDEV")
        let identity = try TestIdentity(user: own.user)
        let thisKey = try Ed25519PrivateKey.generate()
        let otherKey = try Ed25519PrivateKey.generate()
        let thisCurve = try Curve25519PrivateKey.generate()
        let otherCurve = try Curve25519PrivateKey.generate()
        let state: @Sendable (SecretStorageState) async throws -> OwnIdentityState = { secretStorage in
            try await store.read { txn throws(StoreFailure) in try TrustGraph.ownIdentity(of: own, secretStorage: secretStorage, in: txn) }
        }
        let unsignedDevices: [UserId: [DeviceId: JSONValue]] = [
            own.user: [
                own.device: try KeysResponse.device(own.device, of: own.user, key: thisKey, curve: thisCurve, signedBy: nil),
                other: try KeysResponse.device(other, of: own.user, key: otherKey, curve: otherCurve, signedBy: identity.selfSigning),
            ]
        ]
        let signedDevices: [UserId: [DeviceId: JSONValue]] = [
            own.user: [
                own.device: try KeysResponse.device(own.device, of: own.user, key: thisKey, curve: thisCurve, signedBy: identity.selfSigning),
                other: try KeysResponse.device(other, of: own.user, key: otherKey, curve: otherCurve, signedBy: identity.selfSigning),
            ]
        ]

        // Act
        let beforeQuery = try await state(.loaded(.configured))
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [], own: own.user), to: [own.user], in: store)
        let noIdentity = try await state(.loaded(.configured))
        let storageNotLoaded = try await state(.notLoaded)
        try await KeysResponse.apply(try KeysResponse.result(devices: unsignedDevices, identities: [identity], own: own.user), to: [own.user], in: store)
        let unverified = try await state(.loaded(.configured))
        try await KeysResponse.apply(try KeysResponse.result(devices: signedDevices, identities: [identity], own: own.user), to: [own.user], in: store)
        let signedWithoutKeys = try await state(.loaded(.configured))
        let material = try PrivateKeyMaterial(identity.selfSigning.seed)
        try await store.write { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .selfSigning, publicKey: identity.selfSigning.publicKey.bytes, source: .secretShare, in: &txn)
        }
        let selfSigningHeld = try await state(.loaded(.configured))
        let master = identity.master.publicKey
        try await store.write { txn throws(StoreFailure) in _ = try IdentityPins.markVerified(own.user, master: master, in: &txn) }
        let verified = try await state(.loaded(.configured))

        // Assert
        #expect(beforeQuery == .loading)
        #expect(noIdentity == .noIdentity)
        #expect(storageNotLoaded == .loading)
        #expect(unverified == .thisDeviceUnverified(VerificationOptions(verifiers: [other], recovery: .configured)))
        #expect(signedWithoutKeys == .thisDeviceUnverified(VerificationOptions(verifiers: [other], recovery: .configured)))
        #expect(selfSigningHeld == .thisDeviceUnverified(VerificationOptions(verifiers: [other], recovery: .configured)))
        #expect(verified == .verified)
    }
}
