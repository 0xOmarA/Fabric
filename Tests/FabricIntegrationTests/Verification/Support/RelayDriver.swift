import FabricCore
import FabricCrypto
import FabricJSON
import FabricProtocol
import FabricTestServer

/// Another device on a `ToDeviceRelay`, the counterpart of the Fabric device under test in verification and secret
/// sharing (EI 4.4's driver, in process): its Olm account is vodozemac's (`SasOracle`), its device object is signed by
/// that account and, when the test says so, by a user's self-signing key, and it speaks the key verification framework
/// by writing each message from the spec text, so a test can also send the wrong one. Its SAS (ephemeral key, shared
/// secret, codes, MACs, commitment) is vodozemac's too, so Fabric's SAS is checked against an implementation it does not
/// share code with (level L2); the framework messages are the test's reading of the spec (L3, weaker oracle).
///
/// ```swift
/// let driver = try await RelayDriver.make(user: alice, device: try DeviceId("DRIVERDEV"), relay: relay, oracle: oracle)
/// try await driver.publish(signedBy: identity.selfSigning)
/// driver.send("m.key.verification.ready", to: fabric, content: ready)
/// ```
struct RelayDriver: Sendable {
    /// The driver's user.
    let user: UserId
    /// The driver's device.
    let device: DeviceId
    /// The relay it talks through.
    let relay: ToDeviceRelay
    /// The oracle holding its account and SAS objects.
    let oracle: SasOracle
    /// Its vodozemac Olm account.
    let account: OracleAccount

    /// A device `device` of `user` with a new vodozemac account holding `oneTimeKeys` one-time keys; nothing is published
    /// yet.
    static func make(user: UserId, device: DeviceId, relay: ToDeviceRelay, oracle: SasOracle, oneTimeKeys: Int = 0) async throws -> RelayDriver {
        RelayDriver(user: user, device: device, relay: relay, oracle: oracle, account: try await oracle.newAccount(oneTimeKeys: oneTimeKeys))
    }

    /// The device's Ed25519 key.
    var deviceKey: String { account.signingKey }

    /// The device as the MAC info names it.
    var party: MacParty { MacParty(user: user, device: device) }

    /// The device object `/keys/query` lists: self-signed by the account, and signed by `selfSigning` when given.
    func deviceObject(signedBy selfSigning: Ed25519PrivateKey?) async throws -> JSONValue {
        let object: JSONValue = [
            "user_id": .string(user.rawValue), "device_id": .string(device.rawValue),
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": [
                JSONKey("curve25519:\(device.rawValue)"): .string(account.identityKey), JSONKey("ed25519:\(device.rawValue)"): .string(account.signingKey),
            ],
        ]
        let selfSigned = try await signedByDevice(object)
        guard let selfSigning else {
            return selfSigned
        }
        return try KeysResponse.signed(selfSigned, by: user, keyId: "ed25519:\(selfSigning.publicKey.base64)", with: selfSigning)
    }

    /// Publishes the device object (signed by `selfSigning` when given) and offers its one-time keys for claiming.
    func publish(signedBy selfSigning: Ed25519PrivateKey?) async throws {
        relay.publish(device: device, of: user, object: try await deviceObject(signedBy: selfSigning))
        for (index, key) in account.oneTimeKeys.enumerated() {
            let object = try await signedByDevice(["key": .string(key)])
            relay.offerOneTimeKey(ClaimableKey(id: "signed_curve25519:DRV\(index)", object: object), of: user, device: device)
        }
    }

    /// Sends the plaintext to-device event `type` with `content` to Fabric's device.
    func send(_ type: String, content: JSONValue) {
        relay.deliver(type, from: user, content: content)
    }

    /// The messages of `type` Fabric sent to this device (or to every device of its user), in order.
    func received(_ type: String) -> [RelayedMessage] {
        relay.outbox(type: type).filter { $0.user == user.rawValue && ($0.device == device.rawValue || $0.device == "*") }
    }

    /// The last message of `type` Fabric sent to this device in flow `flow`.
    func last(_ type: String, flow: String) throws -> JSONValue {
        guard let message = received(type).last(where: { $0.transaction == flow }) else {
            throw DriverExpectation.missing("\(type) for \(flow)")
        }
        return message.content
    }

    // MARK: Olm

    /// Sends `secret` as an Olm-encrypted `m.secret.send` answering `requestId` to `device` of `fabric`, on a new Olm
    /// session over one of that device's uploaded one-time keys.
    func sendSecret(_ secret: String, answering requestId: String, to fabric: UserId, device fabricDevice: DeviceId) async throws {
        guard let published = relay.publishedDevice(fabricDevice, of: fabric),
            let identityKey = published.field("keys")?.field("curve25519:\(fabricDevice.rawValue)")?.textValue,
            let signingKey = published.field("keys")?.field("ed25519:\(fabricDevice.rawValue)")?.textValue
        else {
            throw DriverExpectation.missing("Fabric's published device keys")
        }
        guard let oneTimeKey = relay.claimOneTimeKey(of: fabric, device: fabricDevice)?.object.field("key")?.textValue else {
            throw DriverExpectation.missing("a one-time key of Fabric's device")
        }
        let session = try await oracle.outboundSession(account, identityKey: identityKey, oneTimeKey: oneTimeKey)
        let payload: JSONValue = [
            "type": "m.secret.send", "content": ["request_id": .string(requestId), "secret": .string(secret)], "sender": .string(user.rawValue),
            "sender_device": .string(device.rawValue), "keys": ["ed25519": .string(account.signingKey)], "recipient": .string(fabric.rawValue),
            "recipient_keys": ["ed25519": .string(signingKey)],
        ]
        let message = try await oracle.encrypt(session, payload.encoded())
        relay.deliver(
            "m.room.encrypted", from: user,
            content: [
                "algorithm": "m.olm.v1.curve25519-aes-sha2", "sender_key": .string(account.identityKey),
                "ciphertext": [JSONKey(identityKey): ["type": .number(JSONNumber(message.type)), "body": .string(message.body)]],
            ])
    }

    /// The decrypted payloads of every Olm message Fabric sent to this device, in order.
    func decryptedPayloads() async throws -> [JSONValue] {
        var payloads: [JSONValue] = []
        for message in received("m.room.encrypted") {
            guard let senderKey = message.content.field("sender_key")?.textValue,
                let mine = message.content.field("ciphertext")?.field(account.identityKey), let body = mine.field("body")?.textValue
            else {
                continue
            }
            let plaintext = try await oracle.decryptPreKey(account, identityKey: senderKey, body: body)
            payloads.append(try JSONDocument.parse(plaintext).root.value())
        }
        return payloads
    }

    /// `object` with the device's own signature over its canonical JSON.
    private func signedByDevice(_ object: JSONValue) async throws -> JSONValue {
        let signature = try await oracle.sign(account, try SignedPayload.canonicalBytes(received: nil, built: object))
        return object.setting("signatures", to: [JSONKey(user.rawValue): [JSONKey("ed25519:\(device.rawValue)"): .string(signature)]])
    }
}

/// What a driver expected and did not find.
enum DriverExpectation: Error {
    /// Fabric never sent or published this.
    case missing(String)
}
