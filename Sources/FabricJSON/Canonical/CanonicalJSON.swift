/// Canonical JSON of the Matrix specification (appendices, "Canonical JSON"; backbone 8.4).
///
/// The shortest UTF-8 encoding with object keys sorted by Unicode code point (which is UTF-8 byte order),
/// the minimal escapes of the appendix grammar, and numbers written as integers in ±(2^53 − 1): `-0`
/// becomes `0` and `1e10` becomes `10000000000`, while fractions and out-of-range values are refused.
/// Signature verification canonicalises the view of the original bytes minus `signatures` and
/// `unsigned`, never a re-encoded model, so fields Fabric does not understand stay covered.
///
/// ```swift
/// let signed = try CanonicalJSON.encode(eventView, strictness: .strict, excludingTopLevelKeys: ["signatures", "unsigned"])
/// ```
package enum CanonicalJSON {
    /// The canonical bytes of a materialised value; duplicate keys are refused.
    package static func encode(_ value: JSONValue) throws(CanonicalJSONError) -> [UInt8] {
        var output: [UInt8] = []
        try write(value, depth: 0, into: &output)
        return output
    }

    /// The canonical bytes of a value read in place from a parsed document.
    ///
    /// `strict` refuses duplicate keys and repaired strings (security fields, 8.4); `lenient` keeps the
    /// last of duplicated keys and the repaired text. `excludingTopLevelKeys` drops members of the
    /// top-level object only.
    package static func encode(
        _ view: JSONView, strictness: CanonicalStrictness, excludingTopLevelKeys: [JSONKey] = []
    ) throws(CanonicalJSONError) -> [UInt8] {
        var output: [UInt8] = []
        try write(view, depth: 0, strictness: strictness, excluding: excludingTopLevelKeys, into: &output)
        return output
    }

    /// Writes a materialised value.
    private static func write(_ value: JSONValue, depth: Int, into output: inout [UInt8]) throws(CanonicalJSONError) {
        guard depth <= JSONValue.maximumDepth else {
            throw .depthLimitExceeded
        }
        switch value {
        case .null, .bool, .string:
            JSONWriter.write(value, into: &output)
        case .number(let number):
            output.append(contentsOf: try CanonicalInteger.text(of: number.text))
        case .array(let values):
            output.append(UInt8(ascii: "["))
            for (offset, element) in values.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                try write(element, depth: depth + 1, into: &output)
            }
            output.append(UInt8(ascii: "]"))
        case .object(let object):
            let sorted = object.members.sorted { $0.key < $1.key }
            if let duplicate = zip(sorted, sorted.dropFirst()).first(where: { $0.0.key == $0.1.key }) {
                throw .duplicateKey(duplicate.0.key.rawValue)
            }
            output.append(UInt8(ascii: "{"))
            for (offset, member) in sorted.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                JSONWriter.writeString(member.key.rawValue.utf8, into: &output)
                output.append(UInt8(ascii: ":"))
                try write(member.value, depth: depth + 1, into: &output)
            }
            output.append(UInt8(ascii: "}"))
        }
    }

    /// Writes a value read from a document.
    private static func write(
        _ view: JSONView, depth: Int, strictness: CanonicalStrictness, excluding: [JSONKey], into output: inout [UInt8]
    ) throws(CanonicalJSONError) {
        guard depth <= JSONValue.maximumDepth else {
            throw .depthLimitExceeded
        }
        switch view.kind {
        case .null, .boolean:
            JSONWriter.write(try read { () throws(JSONDecodingError) in try view.value() }, into: &output)
        case .number:
            let number = try read { () throws(JSONDecodingError) in try view.number() }
            output.append(contentsOf: try CanonicalInteger.text(of: number.text))
        case .string:
            let form = try read { () throws(JSONDecodingError) in try view.stringForm() }
            if form == .repaired, strictness == .strict {
                throw .repairedString
            }
            JSONWriter.writeString(try read { () throws(JSONDecodingError) in try view.string() }.utf8, into: &output)
        case .array:
            output.append(UInt8(ascii: "["))
            for (offset, element) in try read({ () throws(JSONDecodingError) in try view.elements() }).enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                try write(element, depth: depth + 1, strictness: strictness, excluding: [], into: &output)
            }
            output.append(UInt8(ascii: "]"))
        case .object:
            let members = try uniqueMembers(of: view, strictness: strictness, excluding: excluding)
            output.append(UInt8(ascii: "{"))
            for (offset, member) in members.enumerated() {
                if offset > 0 {
                    output.append(UInt8(ascii: ","))
                }
                JSONWriter.writeString(member.key.rawValue.utf8, into: &output)
                output.append(UInt8(ascii: ":"))
                try write(member.value, depth: depth + 1, strictness: strictness, excluding: [], into: &output)
            }
            output.append(UInt8(ascii: "}"))
        }
    }

    /// An object's members sorted by key, without the excluded keys, duplicates resolved per strictness.
    private static func uniqueMembers(
        of view: JSONView, strictness: CanonicalStrictness, excluding: [JSONKey]
    ) throws(CanonicalJSONError) -> [JSONMember] {
        let sorted = try read { () throws(JSONDecodingError) in try view.members() }
            .enumerated()
            .filter { !excluding.contains($0.element.key) }
            .sorted { ($0.element.key, $0.offset) < ($1.element.key, $1.offset) }
            .map(\.element)
        var unique: [JSONMember] = []
        for member in sorted {
            guard let last = unique.last, last.key == member.key else {
                unique.append(member)
                continue
            }
            switch strictness {
            case .strict: throw .duplicateKey(member.key.rawValue)
            case .lenient: unique[unique.count - 1] = member
            }
        }
        return unique
    }

    /// Runs a view accessor, mapping its failure (a view not pointing at a well-formed value).
    private static func read<Value>(_ body: () throws(JSONDecodingError) -> Value) throws(CanonicalJSONError) -> Value {
        do {
            return try body()
        } catch {
            throw .unreadableValue
        }
    }
}

/// How canonicalisation treats content defects of the source document.
package enum CanonicalStrictness: Sendable, Equatable {
    /// Duplicate keys and repaired strings fail: signatures over them cannot be trusted (8.4).
    case strict
    /// Duplicate keys keep their last value and repaired strings their repaired text.
    case lenient
}

/// Why a value has no canonical form.
package enum CanonicalJSONError: Error, Sendable, Equatable {
    /// A number with a non-zero fraction.
    case numberNotInteger(String)
    /// An integer outside ±(2^53 − 1).
    case numberOutOfRange(String)
    /// An object holds this key more than once.
    case duplicateKey(String)
    /// A string needed repair (strict mode).
    case repairedString
    /// Nesting deeper than `JSONValue.maximumDepth`.
    case depthLimitExceeded
    /// The view could not be read (it does not point at a well-formed value).
    case unreadableValue
}
