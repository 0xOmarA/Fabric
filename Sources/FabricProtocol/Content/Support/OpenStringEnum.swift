package import FabricJSON

/// A protocol enum whose set of values the specification keeps open (backbone 8.2).
///
/// Every conforming enum lists its known cases and has a `case unknown(String)` that keeps any other wire
/// value, so a join rule, membership, algorithm or code that a later spec version adds decodes, persists
/// and re-encodes verbatim instead of failing the item that carries it.
///
/// ```swift
/// let rule = JoinRule(wireValue: "knock_restricted")   // .knockRestricted
/// let future = JoinRule(wireValue: "org.example.vip")  // .unknown("org.example.vip")
/// ```
package protocol OpenStringEnum: JSONCodable, Hashable {
    /// Every case except `unknown`, used to map wire values to cases.
    static var knownCases: [Self] { get }

    /// The wire value of this case.
    var wireValue: String { get }

    /// The case that keeps a wire value no known case has.
    static func unknown(_ value: String) -> Self
}

/// Decoding and encoding shared by every open enum.
extension OpenStringEnum {
    /// The case whose wire value equals `wireValue` byte for byte, or `.unknown(wireValue)`.
    package init(wireValue: String) {
        self =
            Self.knownCases.first { $0.wireValue.utf8.elementsEqual(wireValue.utf8) }
            ?? Self.unknown(wireValue)
    }

    /// Decodes a JSON string; any string is a value.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(wireValue: try json.string())
    }

    /// Encodes the wire value as a JSON string.
    package func jsonValue() -> JSONValue {
        .string(wireValue)
    }
}
