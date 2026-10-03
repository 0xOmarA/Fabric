package import FabricJSON

/// Reads the members of one content object and remembers which ones a typed view took (backbone 8.3).
///
/// Every content type decodes through a `ContentFields`: the typed fields are read by name, and
/// `extensions()` returns every other member, so a value that is edited, forwarded or re-sent never loses
/// a key Fabric does not model. Three readers cover the three strictness levels of a field:
/// `required` for what defines the type, `optional` for a field whose wrong type makes the whole item
/// malformed, and `lenient` for a field whose wrong type is treated as absent and left in the extensions
/// so its bytes survive.
///
/// ```swift
/// var fields = try ContentFields(json)
/// let name = try fields.required("name", as: String.self)
/// let extensions = try fields.extensions()
/// ```
package struct ContentFields {
    /// The object being read.
    private let view: JSONView
    /// The keys a typed field took.
    private var consumed: Set<JSONKey> = []

    /// Reads the members of `view`, which must be a JSON object.
    package init(_ view: JSONView) throws(JSONDecodingError) {
        guard view.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: view.kind))
        }
        self.view = view
    }

    /// The member `key` as `T`; a missing or mistyped member fails the item.
    package mutating func required<T: JSONDecodable>(
        _ key: JSONKey, as type: T.Type
    ) throws(JSONDecodingError) -> T {
        let value = try view.decode(type, at: key)
        consumed.insert(key)
        return value
    }

    /// The member `key` as `T`; absent and `null` give `nil`, a mistyped member fails the item.
    package mutating func optional<T: JSONDecodable>(
        _ key: JSONKey, as type: T.Type
    ) throws(JSONDecodingError) -> T? {
        guard let member = view[key], !member.isNull else {
            return nil
        }
        do {
            let value = try T(json: member)
            consumed.insert(key)
            return value
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// The member `key` as `T`; absent, `null` and a mistyped member all give `nil`, and a mistyped member
    /// stays in the extensions.
    package mutating func lenient<T: JSONDecodable>(_ key: JSONKey, as type: T.Type) -> T? {
        guard let value = peek(key, as: type) else {
            return nil
        }
        consumed.insert(key)
        return value
    }

    /// The member `key` as `T` without taking it, for fields that only count as typed together with
    /// another member (`format` with `formatted_body`).
    package func peek<T: JSONDecodable>(_ key: JSONKey, as type: T.Type) -> T? {
        guard let member = view[key], !member.isNull else {
            return nil
        }
        return try? T(json: member)
    }

    /// Marks `keys` as taken by a typed field.
    package mutating func take(_ keys: JSONKey...) {
        consumed.formUnion(keys)
    }

    /// The raw view of member `key`, for fields that need their own decoding rules; it is not taken.
    package func member(_ key: JSONKey) -> JSONView? {
        view[key]
    }

    /// The exact bytes of the whole object.
    package var raw: RawJSON {
        view.raw
    }

    /// Every member no typed field took, in document order.
    package func extensions() throws(JSONDecodingError) -> JSONObject {
        var members: [JSONObject.Member] = []
        for member in try view.members() where !consumed.contains(member.key) {
            do {
                members.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        return JSONObject(members: members)
    }
}
