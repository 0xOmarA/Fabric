import CryptoKit
import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// Signed key objects keep their exact bytes and every unknown member under the signature (backbone
    /// 8.4, EI 1.4), checked against signatures made by vodozemac's `Account`.
    @Suite struct SignedObjectTests {
        /// vodozemac builds and signs a device-keys object, a one-time key and a cross-signing key, each
        /// with members the spec does not define, exactly as the specification says to sign them: the
        /// canonical JSON of the object without `signatures` and `unsigned`.
        private static let signer = """
            import base64, json, sys, vodozemac

            def canonical(value):
                return json.dumps(value, ensure_ascii=False, separators=(',', ':'), sort_keys=True).encode('utf-8')

            account = vodozemac.Account()
            ed = account.ed25519_key.to_base64()
            curve = account.curve25519_key.to_base64()
            user, device = '@alice:example.org', 'DEVICE1'

            def signed(body):
                covered = {k: v for k, v in body.items() if k not in ('signatures', 'unsigned')}
                signature = account.sign(canonical(covered)).to_base64()
                return dict(body, signatures={user: {'ed25519:' + device: signature}})

            device_keys = signed({
                'user_id': user, 'device_id': device,
                'algorithms': ['m.olm.v1.curve25519-aes-sha2', 'm.megolm.v1.aes-sha2'],
                'keys': {'curve25519:' + device: curve, 'ed25519:' + device: ed},
                'org.example.future': {'nested': [1, 2, {'x': '\\u00e9'}]},
                'unsigned': {'device_display_name': 'Laptop'},
            })
            account.generate_one_time_keys(1)
            one_time = list(account.one_time_keys.values())[0].to_base64()
            one_time_key = signed({'key': one_time, 'fallback': True, 'org.example.hint': 'z'})
            cross_signing = signed({
                'user_id': user, 'usage': ['master'], 'keys': {'ed25519:' + ed: ed},
                'org.example.created': 1234567890,
            })
            other_unsigned = dict(device_keys, unsigned={'device_display_name': 'Renamed', 'age': 5})
            json.dump({
                'public': ed, 'device_keys': device_keys, 'one_time_key': one_time_key,
                'cross_signing': cross_signing, 'device_keys_other_unsigned': other_unsigned,
            }, sys.stdout)
            """

        /// The documents vodozemac produced and the public key that signed them.
        private struct Signed {
            /// The signer's Ed25519 public key.
            let publicKey: Curve25519.Signing.PublicKey
            /// The signer's public key as unpadded Base64.
            let publicKeyText: String
            /// The whole output document.
            let root: JSONView
        }

        /// Runs the signer.
        private func produce() throws -> Signed {
            let output = try Support.runPython(Self.signer, arguments: [])
            guard output.status == 0 else {
                throw SupportError.unreadableOutput(output.standardError)
            }
            let root = try JSONDocument.parse(output.standardOutput).root
            let text = try root.decode(String.self, at: "public")
            return Signed(publicKey: try Self.publicKey(text), publicKeyText: text, root: root)
        }

        /// The Ed25519 public key of an unpadded Base64 string.
        private static func publicKey(_ unpadded: String) throws -> Curve25519.Signing.PublicKey {
            try Curve25519.Signing.PublicKey(rawRepresentation: try bytes(unpadded))
        }

        /// The bytes of an unpadded Base64 string.
        private static func bytes(_ unpadded: String) throws -> Data {
            let padded = unpadded + String(repeating: "=", count: (4 - unpadded.count % 4) % 4)
            guard let data = Data(base64Encoded: padded) else {
                throw SupportError.unreadableOutput("not base64: \(unpadded)")
            }
            return data
        }

        /// Whether `signature` by `key` is a valid Ed25519 signature over `message`.
        private static func verifies(_ message: [UInt8], signature: String, key: Curve25519.Signing.PublicKey) throws -> Bool {
            key.isValidSignature(try bytes(signature), for: message)
        }

        /// The signature a device-keys object carries from its own device.
        private func signature(of keys: DeviceKeysObject) throws -> String {
            let user = try UserId("@alice:example.org")
            return try #require(keys.signatures.signature(by: user, key: KeyID(algorithm: .ed25519, identifier: "DEVICE1")))
        }

        /// A signature over an object that carries members Fabric does not model, made by another
        /// implementation, verifies over the bytes Fabric computes, for a device-keys object, a one-time
        /// key and a cross-signing key.
        @Test func unknownFieldsSurviveSignatureCheck() throws {
            // Arrange
            let signed = try produce()
            let user = try UserId("@alice:example.org")
            let device = KeyID(algorithm: .ed25519, identifier: "DEVICE1")

            // Act
            let deviceKeys = try DeviceKeysObject(json: signed.root.member("device_keys"))
            let oneTimeKey = try SignedKeyObject(json: signed.root.member("one_time_key"))
            let crossSigning = try CrossSigningKeyObject(json: signed.root.member("cross_signing"))
            let results = try [
                Self.verifies(
                    deviceKeys.signedBytes(), signature: signature(of: deviceKeys), key: signed.publicKey),
                Self.verifies(
                    oneTimeKey.signedBytes(), signature: try #require(oneTimeKey.signatures.signature(by: user, key: device)),
                    key: signed.publicKey),
                Self.verifies(
                    crossSigning.signedBytes(),
                    signature: try #require(crossSigning.signatures?.signature(by: user, key: device)),
                    key: signed.publicKey),
            ]

            // Assert
            #expect(results == [true, true, true])
            #expect(deviceKeys.extensions["org.example.future"] != nil)
            #expect(oneTimeKey.extensions["org.example.hint"] == "z")
            #expect(oneTimeKey.isFallback)
            #expect(crossSigning.extensions["org.example.created"] == 1_234_567_890)
            #expect(deviceKeys.ed25519Key == signed.publicKeyText)
        }

        /// The bytes of a model rebuilt from the typed fields alone do not verify, which is why signatures
        /// are checked over the received bytes and never over a re-encoding of a model.
        @Test func signatureDoesNotVerifyOverBytesRebuiltFromTypedFieldsOnly() throws {
            // Arrange
            let signed = try produce()
            let received = try DeviceKeysObject(json: signed.root.member("device_keys"))
            let rebuilt = DeviceKeysObject(
                userId: received.userId, deviceId: received.deviceId, algorithms: received.algorithms,
                keys: received.keys, signatures: received.signatures)

            // Act
            let overReceived = try Self.verifies(
                received.signedBytes(), signature: signature(of: received), key: signed.publicKey)
            let overRebuilt = try Self.verifies(
                rebuilt.signedBytes(), signature: signature(of: received), key: signed.publicKey)

            // Assert
            #expect(overReceived)
            #expect(!overRebuilt)
            #expect(rebuilt.received == nil)
        }

        /// `unsigned` is outside the signature, so changing it leaves the signature valid; changing a
        /// covered member does not.
        @Test func unsignedIsOutsideTheSignatureAndCoveredMembersAreInside() throws {
            // Arrange
            let signed = try produce()
            let original = try DeviceKeysObject(json: signed.root.member("device_keys"))
            let renamed = try DeviceKeysObject(json: signed.root.member("device_keys_other_unsigned"))
            let tamperedText = String(decoding: try signed.root.member("device_keys").raw.bytes, as: UTF8.self)
                .replacingOccurrences(of: "m.megolm.v1.aes-sha2", with: "m.megolm.v2.aes-sha2")
            let tampered = try DeviceKeysObject(json: Support.parse(tamperedText))

            // Act
            let originalSignature = try signature(of: original)
            let verdicts = try [original, renamed, tampered].map {
                try Self.verifies($0.signedBytes(), signature: originalSignature, key: signed.publicKey)
            }

            // Assert
            #expect(verdicts == [true, true, false])
            #expect(renamed.unsigned?.deviceDisplayName == "Renamed")
        }

        /// An object with a duplicate key, or a string that needed repair, has no bytes a signature can be
        /// trusted over.
        @Test func duplicateKeysAndRepairedStringsHaveNoSignedBytes() throws {
            // Arrange
            let duplicate = """
                {"user_id":"@a:b","device_id":"D","device_id":"E","algorithms":[],"keys":{},"signatures":{}}
                """
            let repaired = #"{"user_id":"@a:b","device_id":"D","algorithms":[],"keys":{},"signatures":{},"x":"\#\ud800"}"#

            // Act
            let duplicated = try DeviceKeysObject(json: Support.parse(duplicate))
            let broken = try DeviceKeysObject(json: Support.parse(repaired))

            // Assert
            #expect(throws: SignedPayloadError.untrustworthy(.duplicateKey("device_id"))) { try duplicated.signedBytes() }
            #expect(throws: SignedPayloadError.untrustworthy(.repairedString)) { try broken.signedBytes() }
            #expect(duplicated.deviceId.rawValue == "E")
        }

        /// Device keys that miss a strict member do not decode: a missing signature set, key map or
        /// algorithm list could otherwise pass for a device without keys.
        @Test func deviceKeysMissingAStrictMemberFailToDecode() throws {
            // Arrange
            let members = ["user_id", "device_id", "algorithms", "keys", "signatures"]
            let full = #"{"user_id":"@a:b","device_id":"D","algorithms":[],"keys":{"ed25519:D":"k"},"signatures":{}}"#
            let value = try Support.parse(full).value()
            let withoutEach = try members.map { member -> JSONView in
                guard case .object(var object) = value else {
                    throw SupportError.unreadableOutput("not an object")
                }
                object[JSONKey(member)] = nil
                return try Support.parse(String(decoding: JSONValue.object(object).encoded(), as: UTF8.self))
            }

            // Act
            let failures = withoutEach.map { view -> JSONDecodingFailure? in
                do {
                    _ = try DeviceKeysObject(json: view)
                    return nil
                } catch {
                    return (error as? JSONDecodingError)?.failure
                }
            }

            // Assert
            #expect(failures == members.map { JSONDecodingFailure.missingKey(JSONKey($0)) })
        }
    }
}
