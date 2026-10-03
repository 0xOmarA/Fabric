/// Which parts of a top-level object `JSONStreamReader` indexes, fans out and partitions.
///
/// The reader knows JSON, not Matrix: a layout names the top-level key whose value is an object of
/// groups of members (for `/sync`, `rooms` holding `join`, `invite`, `knock`, `leave`, each holding
/// rooms), and the array paths inside each member that may be too large to hold at once (a room's state
/// array). Every other top-level member is a head section.
package struct JSONStreamLayout: Sendable {
    /// The top-level key whose object of groups is fanned out into members.
    package let fanOutKey: JSONKey
    /// Array paths relative to each member that are yielded in parts when they exceed the budget. No path
    /// may be a prefix of another.
    package let partitionPaths: [[JSONKey]]
    /// The largest array part.
    package let partBudget: PartBudget

    /// A layout.
    package init(fanOutKey: JSONKey, partitionPaths: [[JSONKey]], partBudget: PartBudget) {
        self.fanOutKey = fanOutKey
        self.partitionPaths = partitionPaths
        self.partBudget = partBudget
    }

    /// The shape of a classic `/v3/sync` response: rooms fanned out per membership section, each room's
    /// state array (`state`, `state_after`, `invite_state`, `knock_state`) partitioned into parts of at
    /// most 2,000 events or 2 MiB (backbone 2.1 state parts, DC 6.4).
    package static let syncResponse = JSONStreamLayout(
        fanOutKey: "rooms",
        partitionPaths: [["state", "events"], ["state_after", "events"], ["invite_state", "events"], ["knock_state", "events"]],
        partBudget: .statePart)
}

/// The bound of one array part: a part holds at most `maxElements` elements and at most `maxBytes` of
/// their bytes, except that a single element larger than `maxBytes` forms a part on its own.
package struct PartBudget: Sendable, Equatable {
    /// The most elements in one part.
    package let maxElements: Int
    /// The most element bytes in one part.
    package let maxBytes: Int

    /// A budget; both bounds must be positive.
    package init(maxElements: Int, maxBytes: Int) throws(PartBudgetError) {
        guard maxElements > 0, maxBytes > 0 else {
            throw .notPositive
        }
        self.maxElements = maxElements
        self.maxBytes = maxBytes
    }

    /// A budget whose bounds are known to be positive.
    private init(validMaxElements: Int, maxBytes: Int) {
        maxElements = validMaxElements
        self.maxBytes = maxBytes
    }

    /// The state-part bound of backbone 2.1: 2,000 events or 2 MiB.
    package static let statePart = PartBudget(validMaxElements: 2_000, maxBytes: 2 * 1024 * 1024)
}

/// Why a part budget was refused.
package enum PartBudgetError: Error, Sendable, Equatable {
    /// A bound was zero or negative.
    case notPositive
}
