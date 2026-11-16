/// One row's matched instances, decoded from `fabric_instances` (7 bytes each, FabricSQLite's `FTS5Bridge`).
package struct MatchInstances: Sendable, Equatable {
    /// One matched token instance.
    package struct Instance: Sendable, Hashable {
        /// The phrase number in the MATCH expression.
        package let phrase: Int
        /// The column: 0 for `t`, 1 for `f`.
        package let column: Int
        /// The token position in that column.
        package let position: Int32
    }

    /// The instances in FTS5's order.
    package let all: [Instance]

    /// Decodes the function's blob.
    package init(blob: [UInt8]) throws(MatchInstancesError) {
        guard blob.count % 7 == 0 else {
            throw .length(blob.count)
        }
        var all: [Instance] = []
        all.reserveCapacity(blob.count / 7)
        var index = 0
        while index < blob.count {
            let phrase = Int(blob[index]) | Int(blob[index + 1]) << 8
            let position = UInt32(blob[index + 3]) | UInt32(blob[index + 4]) << 8 | UInt32(blob[index + 5]) << 16
                | UInt32(blob[index + 6]) << 24
            all.append(Instance(phrase: phrase, column: Int(blob[index + 2]), position: Int32(bitPattern: position)))
            index += 7
        }
        self.all = all
    }
}

/// A blob that is not a whole number of instances.
package enum MatchInstancesError: Error, Equatable {
    /// The blob's length.
    case length(Int)
}
