package import FabricJSON

/// Decoding helpers of the generated models.
extension JSONView {
    /// The member `key` decoded as `T`; `nil` when the key is absent or holds `null`, because servers
    /// send `null` for members the spec leaves out, and a model that refused it would fail a whole response.
    package func decodeOptional<T: JSONDecodable>(_ type: T.Type, at key: JSONKey) throws(JSONDecodingError) -> T? {
        guard let value = self[key], !value.isNull else {
            return nil
        }
        do {
            return try T(json: value)
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// The members whose keys are not in `keys`, materialised in document order: what a model keeps in its
    /// `extensions` so editing, forwarding and re-encoding lose nothing the spec did not define.
    package func unmodelledMembers(except keys: Set<JSONKey>) throws(JSONDecodingError) -> JSONObject {
        var members: [JSONObject.Member] = []
        for member in try self.members() where !keys.contains(member.key) {
            do {
                members.append(JSONObject.Member(key: member.key, value: try member.value.value()))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        return JSONObject(members: members)
    }
}

/// Encoding shared by generated and handwritten Matrix models.
extension JSONValue {
    /// Keep wire order, including duplicate keys. Omit absent fields but preserve explicit JSON nulls.
    /// Extensions follow the known fields verbatim, even when a key occurs in both.
    package static func object(_ fields: KeyValuePairs<JSONKey, JSONValue?>, extensions: JSONObject) -> JSONValue {
        var members: [JSONObject.Member] = []
        members.reserveCapacity(fields.count + extensions.members.count)
        for (key, value) in fields {
            if let value { members.append(JSONObject.Member(key: key, value: value)) }
        }
        members.append(contentsOf: extensions.members)
        return .object(JSONObject(members: members))
    }
}

/// An object whose members all have one type and whose keys are data (user IDs, room IDs, algorithms,
/// device IDs, event types). Keys compare by bytes; encoding sorts them by bytes, so the same map always
/// encodes to the same bytes (retries send identical requests, backbone 8.3).
package struct JSONMap<Value: JSONCodable & Equatable>: JSONCodable, Equatable {
    /// The entries by key.
    package let entries: [JSONKey: Value]

    /// A map of `entries`.
    package init(_ entries: [JSONKey: Value] = [:]) {
        self.entries = entries
    }

    /// Decodes every member; the first bad member fails the whole map.
    package init(json: JSONView) throws(JSONDecodingError) {
        var entries: [JSONKey: Value] = [:]
        for member in try json.members() {
            do {
                entries[member.key] = try Value(json: member.value)
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        self.entries = entries
    }

    /// Encodes the entries sorted by key.
    package func jsonValue() -> JSONValue {
        .object(
            JSONObject(
                members: entries.sorted { $0.key < $1.key }
                    .map { JSONObject.Member(key: $0.key, value: $0.value.jsonValue()) }))
    }
}

/// Maps of hashable values hash, so models that hold them can be hashed.
extension JSONMap: Hashable where Value: Hashable {
    /// Hashes the entries.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(entries)
    }
}

/// Server delays and timeouts as the wire states them.
extension Duration {
    /// Whole milliseconds, truncated toward zero and saturated at the ends of the `Int64` range, so a
    /// huge duration never traps and the query text is always a plain integer.
    package var wholeMilliseconds: Int64 {
        Int64(clamping: attoseconds / 1_000_000_000_000_000)
    }
}
