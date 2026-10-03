package import FabricJSON

/// A relationship type (`rel_type`; spec "Relationship types"). Open: unknown types are kept verbatim
/// (backbone 8.2), so a relation of a type Fabric does not model still reaches the relations index and
/// re-encodes unchanged.
package enum RelationKind: Sendable, Hashable {
    /// `m.annotation`: reactions.
    case annotation
    /// `m.replace`: edits.
    case replace
    /// `m.reference`: references (polls, verification).
    case reference
    /// `m.thread`: thread replies.
    case thread
    /// Any other type, verbatim.
    case unknown(String)

    /// The type named by `rawValue`, compared by bytes.
    package init(rawValue: String) {
        self =
            switch Array(rawValue.utf8) {
            case Array("m.annotation".utf8): .annotation
            case Array("m.replace".utf8): .replace
            case Array("m.reference".utf8): .reference
            case Array("m.thread".utf8): .thread
            default: .unknown(rawValue)
            }
    }

    /// The type's wire string.
    package var rawValue: String {
        switch self {
        case .annotation: "m.annotation"
        case .replace: "m.replace"
        case .reference: "m.reference"
        case .thread: "m.thread"
        case .unknown(let value): value
        }
    }
}

/// Relationship types decode from and encode to their string.
extension RelationKind: JSONCodable {
    /// Decodes a type string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(rawValue: try json.string())
    }

    /// The type string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}
