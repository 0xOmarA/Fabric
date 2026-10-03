internal import FabricJSON

/// Decoding helpers shared by the protocol models.
extension JSONView {
    /// The elements of an array member, with `key` prefixed to a type-mismatch error.
    func elementsOrThrow(at key: JSONKey) throws(JSONDecodingError) -> [JSONView] {
        do {
            return try elements()
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// Fails with `depthLimitExceeded` when the value cannot be materialised, so a model that re-encodes
    /// parts of it from their bytes (`JSONValue.reparsed`) never meets a value it cannot materialise.
    func requireMaterialisable() throws(JSONDecodingError) {
        _ = try value()
    }
}

/// Collecting the members a model does not interpret.
extension JSONObject {
    /// The members of the object `view` whose keys are not in `keys`, materialised, in order.
    static func unmodelled(in view: JSONView, except keys: Set<JSONKey>) throws(JSONDecodingError) -> JSONObject {
        var object = JSONObject()
        for member in try view.members() where !keys.contains(member.key) {
            do {
                object[member.key] = try member.value.value()
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        return object
    }

    /// An object with `members` in order.
    init(_ members: KeyValuePairs<JSONKey, JSONValue>) {
        self.init(members: members.map { JSONObject.Member(key: $0.key, value: $0.value) })
    }
}

/// Re-encoding kept bytes.
extension JSONValue {
    /// The value of bytes a model kept from a parsed document. The models call this only for bytes of
    /// documents they checked with `requireMaterialisable()`, which always re-parse and materialise; `null`
    /// would stand only for bytes that break that guarantee.
    static func reparsed(_ raw: RawJSON) -> JSONValue {
        (try? raw.document().root.value()) ?? .null
    }
}
