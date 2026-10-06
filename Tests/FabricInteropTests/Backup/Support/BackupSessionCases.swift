import FabricCore
import FabricCrypto
import FabricJSON
import Foundation

/// Backed-up sessions as other clients write them, well formed and broken in each way EI 1.27's import
/// strictness distinguishes, with vodozemac's decision on each (EI 4.1 level L2).
///
/// Every session and every `session_data` is made by vodozemac (`GroupSession`, `PkEncryption`); a broken case
/// alters vodozemac's output or the plaintext it encrypts. The expected outcome is derived from vodozemac
/// alone: its `PkDecryption` must accept the `session_data`, the plaintext must be the spec's
/// `BackedUpSessionData` (an object naming `m.megolm.v1.aes-sha2` with string `sender_key` and `session_key`,
/// read with Foundation's parser, not Fabric's), vodozemac's `InboundGroupSession.import_session` must accept
/// the key, and the key must be the session it is filed under. A case without one of the three
/// `session_data` members cannot be given to `PkDecryption` at all and counts as refused.
enum BackupSessionCases {
    /// The cases, built with `oracle` for a backup whose public key is `recipient`, claiming the device `sender`.
    static func build(recipient: Curve25519PublicKey, sender: CoreKeys, oracle: EIPeer) async throws -> [BackupSessionCase] {
        var cases: [BackupSessionCase] = []
        for recipe in Recipe.allCases {
            let session = try await newSession(oracle)
            let other = try await newSession(oracle)
            let plaintext = recipe.plaintext(session: session, other: other, sender: sender)
            let encrypted = try await oracle.send("pk_encrypt", ["public_key": .string(recipient.base64), "plaintext": .string(Base64.encode(plaintext))])
            let data = recipe.sessionData(
                ciphertext: try encrypted.decode(String.self, at: "ciphertext"), mac: try encrypted.decode(String.self, at: "mac"),
                ephemeral: try encrypted.decode(String.self, at: "ephemeral"))
            cases.append(BackupSessionCase(label: recipe.rawValue, sessionId: session.sessionId, sessionData: data, plaintextSent: plaintext))
        }
        return cases
    }

    /// vodozemac's verdict on each case, opened with `key`.
    static func expectations(_ cases: [BackupSessionCase], key: BackupPrivateKey, oracle: EIPeer) async throws -> [String: Bool] {
        let created = try await oracle.send("pk_decryption_new", ["secret": .string(Base64.encode(key.key.secret.revealed))])
        let handle: JSONValue = .number(JSONNumber(try created.decode(Int64.self, at: "decryption")))
        var verdicts: [String: Bool] = [:]
        for item in cases {
            verdicts[item.label] = try await expectation(item, handle: handle, oracle: oracle)
        }
        return verdicts
    }

    /// Whether vodozemac and the spec's format accept one case.
    private static func expectation(_ item: BackupSessionCase, handle: JSONValue, oracle: EIPeer) async throws -> Bool {
        guard case .object(let data) = item.sessionData, case .string(let ciphertext) = data["ciphertext"], case .string(let mac) = data["mac"],
            case .string(let ephemeral) = data["ephemeral"]
        else {
            return false
        }
        let decrypted = try await oracle.send(
            "pk_decrypt", ["decryption": handle, "ciphertext": .string(ciphertext), "mac": .string(mac), "ephemeral": .string(ephemeral)])
        guard try decrypted.accepted(), let plaintext = try? Base64.decode(try decrypted.decode(String.self, at: "plaintext")),
            let object = try? JSONSerialization.jsonObject(with: Data(plaintext)) as? [String: Any],
            object["algorithm"] as? String == "m.megolm.v1.aes-sha2", object["sender_key"] is String, let key = object["session_key"] as? String
        else {
            return false
        }
        let imported = try await oracle.send("inbound_group_import", ["exported": .string(key)])
        guard try imported.accepted() else {
            return false
        }
        return try imported.decode(String.self, at: "session_id") == item.sessionId
    }

    /// A new vodozemac session exported at index 0.
    private static func newSession(_ oracle: EIPeer) async throws -> CaseSession {
        let group = try await oracle.send("group_new", [:])
        let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(try group.decode(String.self, at: "session_key"))])
        let exported = try await oracle.send(
            "inbound_group_export", ["inbound": .number(JSONNumber(try inbound.decode(Int64.self, at: "inbound"))), "index": 0])
        return CaseSession(sessionId: try group.decode(String.self, at: "session_id"), exported: try exported.decode(String.self, at: "exported"))
    }
}

/// One backed-up session as the server holds it.
struct BackupSessionCase: Sendable {
    /// What is special about it.
    let label: String
    /// The session ID it is filed under.
    let sessionId: String
    /// Its `session_data`.
    let sessionData: JSONValue
    /// The plaintext vodozemac encrypted.
    let plaintextSent: [UInt8]
}

/// A vodozemac session exported at index 0.
private struct CaseSession: Sendable {
    /// Its ID.
    let sessionId: String
    /// The export, Base64.
    let exported: String
}

/// How each case is made.
private enum Recipe: String, CaseIterable {
    /// Every member as the spec writes it.
    case valid
    /// No `sender_claimed_keys` (matrix-rust-sdk#3211).
    case noClaimedKeys = "no sender_claimed_keys"
    /// The forwarding chain written as one string.
    case chainAsString = "forwarding chain as a string"
    /// `shared_history` true.
    case sharedHistory = "shared_history true"
    /// The MAC's first byte flipped.
    case macAltered = "mac altered"
    /// The MAC cut to one byte.
    case macOneByte = "mac one byte"
    /// An empty MAC.
    case macEmpty = "mac empty"
    /// The ciphertext's last byte flipped.
    case ciphertextAltered = "ciphertext last byte altered"
    /// An all-zero ephemeral key.
    case ephemeralZero = "ephemeral zero"
    /// The plaintext is not JSON.
    case notJSON = "plaintext not JSON"
    /// The session key of another session.
    case otherSession = "session key of another session"
    /// The session key cut short.
    case truncatedKey = "session key truncated"
    /// Another algorithm in the plaintext.
    case otherAlgorithm = "unsupported algorithm"
    /// No `mac` member.
    case missingMac = "mac member missing"
    /// Padded Base64 in every member.
    case paddedBase64 = "padded base64"

    /// The plaintext this case encrypts.
    func plaintext(session: CaseSession, other: CaseSession, sender: CoreKeys) -> [UInt8] {
        var object: [String: JSONValue] = [
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(sender.curve25519.base64),
            "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)], "session_key": .string(session.exported),
            "forwarding_curve25519_key_chain": [],
        ]
        switch self {
        case .noClaimedKeys: object["sender_claimed_keys"] = nil
        case .chainAsString: object["forwarding_curve25519_key_chain"] = .string(sender.curve25519.base64)
        case .sharedHistory: object["shared_history"] = true
        case .notJSON: return Array("this is not the session data".utf8)
        case .otherSession: object["session_key"] = .string(other.exported)
        case .truncatedKey: object["session_key"] = .string(String(session.exported.dropLast(40)))
        case .otherAlgorithm: object["algorithm"] = "m.megolm.v2.aes-sha2"
        case .valid, .macAltered, .macOneByte, .macEmpty, .ciphertextAltered, .ephemeralZero, .missingMac, .paddedBase64: break
        }
        return JSONValue.object(JSONObject(members: object.sorted { $0.key < $1.key }.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) }))
            .encoded()
    }

    /// The `session_data` of this case from vodozemac's encryption.
    func sessionData(ciphertext: String, mac: String, ephemeral: String) -> JSONValue {
        var members: [String: String] = ["ciphertext": ciphertext, "mac": mac, "ephemeral": ephemeral]
        let macBytes = (try? Base64.decode(mac)) ?? []
        let cipherBytes = (try? Base64.decode(ciphertext)) ?? []
        switch self {
        case .macAltered: members["mac"] = Base64.encode([(macBytes.first ?? 0) ^ 0x01] + macBytes.dropFirst())
        case .macOneByte: members["mac"] = Base64.encode(Array(macBytes.prefix(1)))
        case .macEmpty: members["mac"] = ""
        case .ciphertextAltered: members["ciphertext"] = Base64.encode(cipherBytes.dropLast() + [(cipherBytes.last ?? 0) ^ 0x5A])
        case .ephemeralZero: members["ephemeral"] = Base64.encode(Array(repeating: 0, count: 32))
        case .missingMac: members["mac"] = nil
        case .paddedBase64: members = members.mapValues { $0 + String(repeating: "=", count: (4 - $0.count % 4) % 4) }
        case .valid, .noClaimedKeys, .chainAsString, .sharedHistory, .notJSON, .otherSession, .truncatedKey, .otherAlgorithm: break
        }
        return .object(JSONObject(members: members.sorted { $0.key < $1.key }.map { JSONObject.Member(key: JSONKey($0.key), value: .string($0.value)) }))
    }
}
