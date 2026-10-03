/// The per-item decode result; collections decode element by element (backbone 8.2).
///
/// A malformed element is kept inert with its exact bytes and the reason, so it never shifts or blocks
/// the others (C47); an element of a type Fabric does not model is kept verbatim for later builds.
package enum Decoded<Value: Sendable>: Sendable {
    /// Decoded into the typed view; raw bytes kept alongside.
    case valid(Value, RawJSON)
    /// A known envelope whose type or content Fabric does not model; kept verbatim.
    case unrecognized(RawJSON)
    /// Fails a constraint; kept verbatim with the reason and path.
    case malformed(RawJSON, JSONDecodingError)

    /// The exact bytes of the item, whatever the outcome.
    package var raw: RawJSON {
        switch self {
        case .valid(_, let raw), .unrecognized(let raw), .malformed(let raw, _): raw
        }
    }
}

/// Per-item decoding of `JSONDecodable` values.
extension Decoded where Value: JSONDecodable {
    /// Decodes one item; a decoder signals an unmodelled type by throwing `.unrecognized`.
    package static func decode(from view: JSONView) -> Decoded<Value> {
        do {
            return .valid(try Value(json: view), view.raw)
        } catch {
            switch error.failure {
            case .unrecognized:
                return .unrecognized(view.raw)
            case .missingKey, .typeMismatch, .invalidNumber, .numberOutOfRange, .depthLimitExceeded, .constraint:
                return .malformed(view.raw, error)
            }
        }
    }
}

/// Results of equatable values compare case by case.
extension Decoded: Equatable where Value: Equatable {}
