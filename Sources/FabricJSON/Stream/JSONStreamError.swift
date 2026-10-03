/// Why a body could not be indexed or read by `JSONStreamReader`.
package enum JSONStreamError: Error, Sendable, Equatable {
    /// The body breaks the JSON grammar (or a spilled file could not be read).
    case grammar(JSONParseError)
    /// The top-level value is not an object.
    case notAnObject
    /// An indexed value no longer reads as indexed: the spill file changed underneath the reader.
    case bodyChanged
}
