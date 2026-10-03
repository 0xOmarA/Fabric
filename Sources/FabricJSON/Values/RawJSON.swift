/// The exact bytes of one received value (backbone 8.3).
///
/// Every received event and signed object is stored as its `RawJSON`; typed views are derived, so a later
/// build can re-decode stored rows and signatures are checked over these bytes, never over a re-encoding.
package struct RawJSON: Sendable, Hashable {
    /// The bytes.
    package let bytes: [UInt8]

    /// Wraps bytes that were taken from a parsed document or read back from storage.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Parses the bytes again.
    package func document() throws(JSONParseError) -> JSONDocument {
        try JSONDocument.parse(bytes)
    }
}
