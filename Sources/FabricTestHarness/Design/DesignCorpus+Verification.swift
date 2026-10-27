internal import FabricCore
internal import FabricJSON
internal import Foundation

/// Identity verification in the corpus (DESIGN.md 5.2 rows 2 and 16: "SAS between Fabric and Alice's nio device",
/// "verified, then Priya resets her identity"): the person's nio peer publishes a cross-signing identity and, as the
/// EI verification driver (`Tests/Peers/EI/ext_ei_verify.py`), requests verification of Fabric's device by to-device
/// and runs SAS with the v2 MAC over its device key and its master key; Fabric answers through the verification sheet
/// its window shows (accept, then confirm the codes), so the verified state comes from Fabric's own flow.
extension DesignCorpus {
    /// Verifies `person` with Fabric and returns the person's master key.
    func verify(_ person: CorpusPerson) async throws(CorpusFailure) -> String {
        let peer = try await peer(person)
        let me = try await account(.me)
        let device = fabric.deviceIdentifier
        let identity = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_ei_verify_identity", ["sign_self": true])
        }
        let master = try decoded("identity answer") { () throws(JSONDecodingError) in try identity.decode(String.self, at: "master") }
        let deviceKey = try decoded("identity answer") { () throws(JSONDecodingError) in try identity.decode(String.self, at: "device_key") }
        try await fabric.waitForIdentity(of: peer.account.userID)
        let txn = "design-verify-\(person.localpart)-\(UUID().uuidString.prefix(8).lowercased())"
        let now = try await harness { () async throws(HarnessFailure) -> JSONView in try await peer.peer.send("ext_design_now_ms") }
        let timestamp = try decoded("clock answer") { () throws(JSONDecodingError) in try now.decode(Int64.self, at: "now_ms") }
        let own: JSONValue = .string(peer.account.deviceID.rawValue)
        try await toDevice(peer, "m.key.verification.request", to: me, device: device, [
            "transaction_id": .string(txn), "from_device": own, "methods": ["m.sas.v1"], "timestamp": .number(JSONNumber(timestamp)),
        ])
        try await fabric.acceptVerification(txn)
        _ = try await awaitToDevice(peer, "m.key.verification.ready", txn: txn)
        let created = try await harness { () async throws(HarnessFailure) -> JSONView in try await peer.peer.send("ext_ei_sas_create", ["txn": .string(txn)]) }
        let peerKey = try decoded("sas key") { () throws(JSONDecodingError) in try created.decode(String.self, at: "key") }
        let start: JSONValue = [
            "transaction_id": .string(txn), "from_device": own, "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"],
            "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
        ]
        try await toDevice(peer, "m.key.verification.start", to: me, device: device, start)
        let accept = try await awaitToDevice(peer, "m.key.verification.accept", txn: txn)
        try await toDevice(peer, "m.key.verification.key", to: me, device: device, ["transaction_id": .string(txn), "key": .string(peerKey)])
        let fabricKeyMessage = try await awaitToDevice(peer, "m.key.verification.key", txn: txn)
        let fabricKey = try decoded("Fabric's key") { () throws(JSONDecodingError) in try fabricKeyMessage.decode(String.self, at: "key") }
        let commitment = try decoded("Fabric's accept") { () throws(JSONDecodingError) in try accept.decode(String.self, at: "commitment") }
        let checked = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send(
                "ext_ei_sas_check_commitment", ["txn": .string(txn), "key": .string(fabricKey), "start": start, "commitment": .string(commitment)])
        }
        guard (try? checked.decode(Bool.self, at: "accepted")) == true else {
            throw .unexpectedAnswer("Fabric's commitment does not match its key in \(txn)")
        }
        _ = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_ei_sas_establish", ["txn": .string(txn), "key": .string(fabricKey)])
        }
        try await fabric.confirmVerificationCodes(txn)
        _ = try await awaitToDevice(peer, "m.key.verification.mac", txn: txn)
        let mac = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send(
                "ext_ei_sas_mac",
                [
                    "txn": .string(txn), "sender": [.string(peer.account.userID.rawValue), own], "receiver": [.string(me.userID.rawValue), .string(device)],
                    "keys": [[.string("ed25519:\(peer.account.deviceID.rawValue)"), .string(deviceKey)], [.string("ed25519:\(master)"), .string(master)]],
                ])
        }
        let content = try decoded("mac answer") { () throws(JSONDecodingError) in try mac.member("content").value() }
        try await toDevice(peer, "m.key.verification.mac", to: me, device: device, content)
        try await fabric.confirmVerification(txn)
        return master
    }

    /// Publishes a new cross-signing identity for `person`, replacing the verified one (an identity reset).
    func resetIdentity(of person: CorpusPerson) async throws(CorpusFailure) {
        let peer = try await peer(person)
        let account = try await account(person)
        _ = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_ei_verify_identity", ["sign_self": true, "password": .string(account.password)])
        }
    }

    /// Sends one plaintext to-device event from `peer`.
    private func toDevice(_ peer: NioPeer, _ type: String, to user: TestAccount, device: String, _ content: JSONValue) async throws(CorpusFailure) {
        _ = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send(
                "ext_ei_verify_send", ["type": .string(type), "user": .string(user.userID.rawValue), "device": .string(device), "content": content])
        }
    }

    /// The content of the next to-device event of `type` in flow `txn` that `peer` receives.
    private func awaitToDevice(_ peer: NioPeer, _ type: String, txn: String) async throws(CorpusFailure) -> JSONView {
        let answer = try await harness { () async throws(HarnessFailure) -> JSONView in
            try await peer.peer.send("ext_ei_verify_await", ["type": .string(type), "txn": .string(txn), "timeout_s": 90], timeout: .seconds(120))
        }
        return try decoded("\(type) answer") { () throws(JSONDecodingError) in try answer.member("content") }
    }
}
