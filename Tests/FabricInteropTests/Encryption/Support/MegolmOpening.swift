import FabricCore
import FabricE2EE
import FabricJSON
import Foundation

/// Opens Fabric's Megolm output with vodozemac (EI 4.1 level L2): the session is imported from Fabric's own
/// inbound copy, and each ciphertext is decrypted by vodozemac's `InboundGroupSession`, so a payload Fabric
/// built is read back by an independent implementation.
struct MegolmOpening: Sendable {
    /// The oracle.
    let oracle: Vodozemac
    /// vodozemac's inbound session handle.
    let inbound: Int64

    /// The session exported as `exported` (Base64), imported into vodozemac.
    static func importing(_ exported: String, into oracle: Vodozemac) async throws -> MegolmOpening {
        let result = try await oracle.send("inbound_group_import", ["exported": .string(exported)])
        return MegolmOpening(oracle: oracle, inbound: try result.member("inbound").int64())
    }

    /// vodozemac's plaintext payload of `encrypted` and the index it reports, or nil when it refuses it.
    func open(_ encrypted: EncryptedContent) async throws -> OpenedPayload? {
        guard case .object(let content) = encrypted.content, case .string(let ciphertext) = content["ciphertext"] ?? .null else {
            return nil
        }
        let result = try await oracle.send(
            "inbound_group_decrypt", ["inbound": .number(JSONNumber(inbound)), "body": .string(ciphertext)])
        guard (try result.decodeIfPresent(Bool.self, at: "accepted")) == true,
            let bytes = Data(base64Encoded: Self.padded(try result.member("plaintext").string()))
        else {
            return nil
        }
        return OpenedPayload(
            payload: try JSONDocument.parse(Array(bytes)).root.value(), index: try result.member("index").int64())
    }

    /// Base64 text with its padding restored.
    private static func padded(_ text: String) -> String {
        text + String(repeating: "=", count: (4 - text.count % 4) % 4)
    }
}

/// One payload vodozemac decrypted.
struct OpenedPayload: Sendable, Equatable {
    /// The `{"type", "content", "room_id"}` payload.
    let payload: JSONValue
    /// The message index vodozemac reported.
    let index: Int64
}
