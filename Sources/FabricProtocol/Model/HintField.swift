internal import FabricCore
package import FabricJSON

/// An optional, server-generated field read leniently: absent, present, or present but not decodable
/// (backbone 8.2, Law 17).
///
/// Used for hints such as `unsigned.age`, `prev_batch` and room summary counts, whose defects must not make
/// the surrounding event or room malformed (one bad hint never drops a message), yet must not read as
/// absent either: `invalid` keeps the bytes and the reason, so consumers decide what an unreadable hint
/// means instead of mistaking it for "not sent".
///
/// ```swift
/// switch event.unsigned.age {
/// case .present(let milliseconds): ...
/// case .absent, .invalid: ...
/// }
/// ```
package enum HintField<Value: Sendable>: Sendable {
    /// The key is absent.
    case absent
    /// The key is present and decoded.
    case present(Value)
    /// The key is present but its value does not decode; kept with its bytes and the reason.
    case invalid(RawJSON, JSONDecodingError)

    /// The value when present and decoded.
    package var value: Value? {
        switch self {
        case .present(let value): value
        case .absent, .invalid: nil
        }
    }

    /// The member `key` of `container` decoded with `decode`; a container that is not an object has no
    /// members, so the field is absent.
    static func read(
        _ key: JSONKey, of container: JSONView, _ decode: (JSONView) throws(JSONDecodingError) -> Value
    ) -> HintField<Value> {
        guard let view = container[key] else {
            return .absent
        }
        do {
            return .present(try decode(view))
        } catch {
            return .invalid(view.raw, error.prefixed(with: .key(key)))
        }
    }
}

/// Reading decodable hints.
extension HintField where Value: JSONDecodable {
    /// The member `key` of `container` decoded as `Value`.
    static func read(_ key: JSONKey, of container: JSONView) -> HintField<Value> {
        read(key, of: container) { view throws(JSONDecodingError) in try Value(json: view) }
    }
}

/// Hints of equatable values compare case by case.
extension HintField: Equatable where Value: Equatable {}

/// Reading counts.
extension HintField where Value == Int64 {
    /// The member `key` of `container` as a count, brought into `WireNumber.count`'s range.
    static func readCount(_ key: JSONKey, of container: JSONView) -> HintField<Int64> {
        read(key, of: container) { view throws(JSONDecodingError) in WireNumber.count(try view.int64()) }
    }
}
