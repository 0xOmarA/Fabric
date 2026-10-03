package import FabricJSON

/// Where an intent came from, kept in its sealed payload envelope (backbone 4.3: the importer keeps the
/// command's `CommandOrigin` on the intent payload, and DC and PN read it from the intent).
package enum IntentSource: Sendable, Hashable, JSONCodable {
    /// Imported from a command with this origin.
    case command(CommandOrigin)
    /// Created inside the store by a projection, another intent or the runtime.
    case internalWork

    /// JSON form: `{"type":"command","origin":...}` or `{"type":"internal"}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .command(let origin): ["type": "command", "origin": origin.jsonValue()]
        case .internalWork: ["type": "internal"]
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "type") {
        case "command": self = .command(try json.decode(CommandOrigin.self, at: "origin"))
        case "internal": self = .internalWork
        default: throw StoredReasonText.violation("work.intentSource.type")
        }
    }
}

/// The plaintext of `intent.payload`: the intent's source and the kind's payload, which the kind decodes at
/// the row's `payload_version`.
///
/// JSON form `{"source": <IntentSource>, "state": <kind payload>}`; the envelope itself never changes shape,
/// so every build reads the source of every row, even one whose payload version it does not know.
struct IntentEnvelope {
    /// Where the intent came from.
    let source: IntentSource
    /// The kind's payload.
    let state: JSONValue

    /// The bytes to seal.
    func encoded() -> [UInt8] {
        let value: JSONValue = ["source": source.jsonValue(), "state": state]
        return value.encoded()
    }

    /// Decodes unsealed bytes into the source and a view of the payload.
    static func decode(_ bytes: [UInt8]) throws(JSONDecodingError) -> DecodedIntentEnvelope {
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(bytes)
        } catch {
            throw StoredReasonText.violation("work.intentEnvelope.grammar")
        }
        let root = document.root
        return DecodedIntentEnvelope(
            source: try root.decode(IntentSource.self, at: "source"), state: try root.member("state"))
    }
}

/// An unsealed envelope with the payload still a view.
struct DecodedIntentEnvelope: Sendable {
    /// Where the intent came from.
    let source: IntentSource
    /// The kind's payload.
    let state: JSONView
}
