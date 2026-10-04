internal import FabricJSON

/// The `[tag, parts...]` JSON array every shared-document edit and patch persists as (intent payloads and
/// `shared_document_pending.patch`), read back positionally with typed failures.
///
/// ```swift
/// let tagged = try TaggedJSON(json, rule: "directPatch")
/// switch (tagged.tag, tagged.parts.count) {
/// case ("add", 2): self = .add(try UserId(json: tagged.parts[0]), try RoomId(json: tagged.parts[1]))
/// default: throw tagged.unknown()
/// }
/// ```
struct TaggedJSON {
    /// The first element.
    let tag: String
    /// The elements after the tag.
    let parts: [JSONView]
    /// The rule name failures report.
    let rule: String

    /// Splits a tagged array; an empty array or a non-string tag is a violation of `rule`.
    init(_ json: JSONView, rule: String) throws(JSONDecodingError) {
        let elements = try json.elements()
        guard let head = elements.first, case .string = head.kind else {
            throw Self.violation(rule)
        }
        tag = try head.string()
        parts = Array(elements.dropFirst())
        self.rule = rule
    }

    /// The failure of a tag or arity this build does not know.
    func unknown() -> JSONDecodingError {
        Self.violation(rule)
    }

    /// A constraint violation named `sync.sharedDocument.<rule>`.
    static func violation(_ rule: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.sharedDocument.\(rule)")))
    }
}
