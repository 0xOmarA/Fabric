package import FabricJSON

/// Builds the JSON object of one content type from its typed fields and its extensions (backbone 8.3).
///
/// Typed fields are written first in the order the type declares them; `finish(extensions:)` then appends
/// the extension members, skipping any key a typed field already wrote, so a value that was decoded with
/// `ContentFields` encodes back to the same members.
package struct ContentWriter {
    /// The members written so far.
    private var members: [JSONObject.Member] = []

    /// An empty object.
    package init() {}

    /// Writes `value` under `key`.
    package mutating func write(_ key: JSONKey, _ value: some JSONEncodable) {
        members.append(JSONObject.Member(key: key, value: value.jsonValue()))
    }

    /// Writes `value` under `key` when there is one.
    package mutating func writeIfPresent(_ key: JSONKey, _ value: (some JSONEncodable)?) {
        guard let value else {
            return
        }
        write(key, value)
    }

    /// The object with `extensions` appended.
    package func finish(extensions: JSONObject) -> JSONValue {
        let written = Set(members.map(\.key))
        let remaining = extensions.members.filter { !written.contains($0.key) }
        return .object(JSONObject(members: members + remaining))
    }
}
