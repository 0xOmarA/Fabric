internal import FabricCore
package import FabricJSON

/// The content of an `m.room.encryption` state event.
package struct RoomEncryptionContent: JSONCodable, Sendable, Hashable {
    /// The encryption algorithm of the room.
    package var algorithm: EncryptionAlgorithm
    /// How long a Megolm session is used, in milliseconds; a week when absent.
    package var rotationPeriodMs: Int64?
    /// How many messages a Megolm session encrypts; 100 when absent.
    package var rotationPeriodMsgs: Int64?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An encryption content.
    package init(
        algorithm: EncryptionAlgorithm,
        rotationPeriodMs: Int64? = nil,
        rotationPeriodMsgs: Int64? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.algorithm = algorithm
        self.rotationPeriodMs = rotationPeriodMs
        self.rotationPeriodMsgs = rotationPeriodMsgs
        self.extensions = extensions
    }

    /// Decodes an encryption content; a missing `algorithm` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        algorithm = try fields.required("algorithm", as: EncryptionAlgorithm.self)
        rotationPeriodMs = fields.lenient("rotation_period_ms", as: Int64.self).map(WireNumber.milliseconds)
        rotationPeriodMsgs = fields.lenient("rotation_period_msgs", as: Int64.self).map(WireNumber.count)
        extensions = try fields.extensions()
    }

    /// Encodes the encryption content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("algorithm", algorithm)
        writer.writeIfPresent("rotation_period_ms", rotationPeriodMs)
        writer.writeIfPresent("rotation_period_msgs", rotationPeriodMsgs)
        return writer.finish(extensions: extensions)
    }
}

/// An encryption `algorithm`, in room state, in `m.room.encrypted` and in key-sharing events.
package enum EncryptionAlgorithm: OpenStringEnum {
    /// `m.olm.v1.curve25519-aes-sha2`: Olm, for to-device messages.
    case olmV1
    /// `m.megolm.v1.aes-sha2`: Megolm, for room messages.
    case megolmV1
    /// An algorithm Fabric does not support.
    case unknown(String)

    /// The known algorithms.
    package static var knownCases: [EncryptionAlgorithm] { [.olmV1, .megolmV1] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .olmV1: "m.olm.v1.curve25519-aes-sha2"
        case .megolmV1: "m.megolm.v1.aes-sha2"
        case .unknown(let value): value
        }
    }
}
