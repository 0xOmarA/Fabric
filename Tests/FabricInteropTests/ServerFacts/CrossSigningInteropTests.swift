import CryptoKit
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

extension ServerFactsInteropTests {
    /// First publication works without a challenge. Replacing an existing identity requires interactive auth.
    @Test func crossSigningPublicationAndReplacement() async throws {
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let bob = try await tenant.registerUser(prefix: "bob")
        let user = bob.userID.rawValue
        let id = bob.deviceID.rawValue
        func post(_ path: String, _ body: JSONValue, as caller: TestAccount) async throws -> JSONValue {
            try await Self.call(tenant, .post, path, body: body, as: caller)
                .requiring(status: 200..<300, path: path).document().root.value()
        }
        func sync(since: String? = nil) async throws -> JSONValue {
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: since.map { ["since": $0] } ?? [:])
            return try await tenant.request(request, as: bob).document().root.value()
        }
        func matches(_ response: JSONValue?, _ key: JSONValue) throws -> Bool {
            try response.map { try CanonicalJSON.encode($0) == CanonicalJSON.encode(key) } ?? false
        }

        let device = Curve25519.Signing.PrivateKey()
        let master = Curve25519.Signing.PrivateKey()
        let selfSigning = Curve25519.Signing.PrivateKey()
        let userSigning = Curve25519.Signing.PrivateKey()
        let otherMaster = Curve25519.Signing.PrivateKey()
        let unsignedDevice: JSONValue = [
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"], "device_id": .string(id),
            "keys": .object(
                JSONObject(members: [
                    .init(key: JSONKey("curve25519:\(id)"), value: "curve"),
                    .init(key: JSONKey("ed25519:\(id)"), value: .string(Self.publicKey(device))),
                ])),
            "user_id": .string(user),
        ]
        let deviceKeys = try Self.signed(unsignedDevice, by: device, keyId: id, user: user)
        let masterKey = try Self.crossSigningKey(master, usage: "master", user: user, signer: nil)
        let selfSigningKey = try Self.crossSigningKey(selfSigning, usage: "self_signing", user: user, signer: master)
        let userSigningKey = try Self.crossSigningKey(userSigning, usage: "user_signing", user: user, signer: master)
        _ = try await post("keys/upload", ["device_keys": deviceKeys], as: bob)
        let before = try await sync()
        let upload: JSONValue = ["master_key": masterKey, "self_signing_key": selfSigningKey, "user_signing_key": userSigningKey]
        let path = "keys/device_signing/upload"
        _ = try await post(path, upload, as: bob)
        let changed = try await sync(since: #require(before.field("next_batch")?.textValue))
        #expect(changed.field("device_lists")?.field("changed")?.arrayElements?.contains(.string(user)) == true)

        let query: JSONValue = ["device_keys": .object(JSONObject(members: [.init(key: JSONKey(user), value: [])]))]
        for caller in [alice, bob] {
            let answer = try await post("keys/query", query, as: caller)
            #expect(try matches(answer.field("master_keys")?.field(user), masterKey))
            #expect(try matches(answer.field("self_signing_keys")?.field(user), selfSigningKey))
            let visible = answer.field("user_signing_keys")?.field(user)
            if caller.userID == bob.userID {
                #expect(try matches(visible, userSigningKey))
            } else {
                #expect(visible == nil)
            }
        }

        _ = try await post(path, upload, as: bob)
        let newMasterKey = try Self.crossSigningKey(otherMaster, usage: "master", user: user, signer: nil)
        let challenge = try await Self.call(tenant, .post, path, body: ["master_key": newMasterKey], as: bob)
        #expect(challenge.status == 401)
        let response = try challenge.document().root.value()
        #expect(response.field("session")?.textValue != nil)
        #expect(response.field("flows")?.arrayElements?.map { $0.field("stages") } == [["m.login.password"]])

        let beforeSignature = try await sync()
        let signature = try Self.signed(unsignedDevice, by: selfSigning, keyId: Self.publicKey(selfSigning), user: user)
        let signatures = JSONValue.object(JSONObject()).setting(user, to: JSONValue.object(JSONObject()).setting(id, to: signature))
        let signed = try await post("keys/signatures/upload", signatures, as: bob)
        #expect(signed.field("failures")?.objectMembers?.isEmpty != false)
        let signedChange = try await sync(since: #require(beforeSignature.field("next_batch")?.textValue))
        #expect(signedChange.field("device_lists")?.field("changed")?.arrayElements?.contains(.string(user)) == true)
        let answered = try await post("keys/query", query, as: alice)
        let carried = answered.field("device_keys")?.field(user)?.field(id)?.field("signatures")?.field(user)
        #expect(carried?.field("ed25519:\(Self.publicKey(selfSigning))") != nil)
        #expect(carried?.field("ed25519:\(id)") != nil)

        let newSelfSigning = Curve25519.Signing.PrivateKey()
        let newUserSigning = Curve25519.Signing.PrivateKey()
        let newSelfSigningKey = try Self.crossSigningKey(newSelfSigning, usage: "self_signing", user: user, signer: otherMaster)
        let auth: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user)], "password": .string(bob.password),
        ]
        let authenticated: JSONValue = [
            "auth": auth, "master_key": newMasterKey, "self_signing_key": newSelfSigningKey,
            "user_signing_key": try Self.crossSigningKey(newUserSigning, usage: "user_signing", user: user, signer: otherMaster),
        ]
        _ = try await post(path, authenticated, as: bob)
        let after = try await post("keys/query", query, as: alice)
        #expect(try matches(after.field("master_keys")?.field(user), newMasterKey))
        #expect(try matches(after.field("self_signing_keys")?.field(user), newSelfSigningKey))
    }

    /// The unpadded base64 public key of `key`, as Matrix writes Ed25519 keys.
    private static func publicKey(_ key: Curve25519.Signing.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// `object` signed by `key` as `ed25519:<keyId>` of `user`: the canonical JSON of the object without `signatures`
    /// and `unsigned`, signed, the signature added under `signatures`.
    private static func signed(_ object: JSONValue, by key: Curve25519.Signing.PrivateKey, keyId: String, user: String) throws -> JSONValue {
        let bytes = try CanonicalJSON.encode(object.removing(["signatures", "unsigned"]))
        let signature = try key.signature(for: Data(bytes)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let existing = object.field("signatures") ?? [:]
        let mine = (existing.field(user) ?? [:]).setting("ed25519:\(keyId)", to: .string(signature))
        return object.setting("signatures", to: existing.setting(user, to: mine))
    }

    /// A cross-signing key of `user` with `usage`, signed by `signer` (the master key) when there is one.
    private static func crossSigningKey(_ key: Curve25519.Signing.PrivateKey, usage: String, user: String, signer: Curve25519.Signing.PrivateKey?)
        throws -> JSONValue
    {
        let identifier = Self.publicKey(key)
        let unsigned: JSONValue = [
            "keys": .object(JSONObject(members: [.init(key: JSONKey("ed25519:\(identifier)"), value: .string(identifier))])), "usage": [.string(usage)],
            "user_id": .string(user),
        ]
        guard let signer else {
            return unsigned
        }
        return try Self.signed(unsigned, by: signer, keyId: Self.publicKey(signer), user: user)
    }
}
