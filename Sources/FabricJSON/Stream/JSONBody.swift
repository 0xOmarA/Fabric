/// The bytes of a large JSON body: in memory, or in a source read by range such as a spill file
/// (backbone 2.1).
package enum JSONBody: Sendable {
    /// A body held in memory (up to the 4 MiB spill threshold of the sync engine).
    case memory([UInt8])
    /// A body read by byte range (FabricCore's `FileByteSource` for spill files), in chunks so memory stays
    /// bounded.
    case source(any JSONByteSource)
}

/// Bytes that can be read by range without holding them all, such as a spilled response body.
///
/// FabricJSON uses Foundation for `Data` only (backbone 1.1), so file access lives with the caller: FabricCore's
/// `FileByteSource` reads spill files, tests supply their own sources.
package protocol JSONByteSource: Sendable {
    /// The total number of bytes.
    var byteCount: Int { get }
    /// Exactly the bytes of `range`, which lies within `0..<byteCount`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8]
}

/// Why a byte source could not deliver a range.
package enum JSONByteSourceError: Error, Sendable, Equatable {
    /// Reading failed at this offset.
    case unreadable(offset: Int)
}
