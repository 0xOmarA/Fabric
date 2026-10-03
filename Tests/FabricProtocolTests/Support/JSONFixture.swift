import FabricJSON

/// Parsing of JSON written in tests.
enum JSONFixture {
    /// The root view of `text`.
    static func view(_ text: String) throws -> JSONView {
        try JSONDocument.parse(Array(text.utf8)).root
    }

    /// The canonical JSON of `text`, as a string, for comparisons that ignore member order.
    static func canonical(_ text: String) throws -> String {
        String(decoding: try CanonicalJSON.encode(try view(text), strictness: .strict), as: UTF8.self)
    }

    /// The canonical JSON of `value`, as a string.
    static func canonical(_ value: JSONValue) throws -> String {
        String(decoding: try CanonicalJSON.encode(value), as: UTF8.self)
    }
}
