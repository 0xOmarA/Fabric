package import FabricStore

/// A position in one persisted order: a room's main sequence, an island, or a thread (DC 7.1).
///
/// Every timeline item keeps its key for life, so scroll anchors and receipt positions stay stable while
/// history is inserted around them. Keys compare by their stored bytes: 8 bytes big-endian of `major` with
/// the sign bit flipped, then the `minor` bytes, which never end in a zero byte, so byte order equals
/// `(major, minor)` order and there is always room for another key between two distinct keys.
///
/// ```swift
/// let first = OrderKey(major: 0)
/// let next = try OrderKey.between(.key(first), .open, count: 3, packing: .againstLower)   // majors 1, 2, 3
/// ```
package struct OrderKey: Sendable, Hashable, Comparable {
    /// The integer part: appends increment it, prepends decrement it, gaps reserve 2^32 of it.
    package let major: Int64
    /// The fraction for the rare insertion between two adjacent majors; never ends in a zero byte.
    package let minor: [UInt8]

    /// The key at a whole major.
    package init(major: Int64) {
        self.major = major
        minor = []
    }

    /// A key with a fraction; a fraction ending in a zero byte would equal a shorter one and is refused.
    package init(major: Int64, minor: [UInt8]) throws(OrderKeyError) {
        guard minor.last != 0 else {
            throw .trailingZero
        }
        self.major = major
        self.minor = minor
    }

    /// Decodes a stored `order_key` BLOB.
    package init(bytes: [UInt8]) throws(OrderKeyError) {
        guard bytes.count >= 8 else {
            throw .tooShort(bytes.count)
        }
        let flipped = bytes.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        try self.init(major: Int64(bitPattern: flipped ^ Self.signBit), minor: Array(bytes.dropFirst(8)))
    }

    /// The stored BLOB: the flipped major big-endian, then the fraction.
    package var bytes: [UInt8] {
        let flipped = UInt64(bitPattern: major) ^ Self.signBit
        return (0..<8).reversed().map { UInt8(truncatingIfNeeded: flipped >> (8 * $0)) } + minor
    }

    /// `(major, minor)` order, which is the stored byte order; a fraction that is a prefix of another sorts first.
    package static func < (lhs: OrderKey, rhs: OrderKey) -> Bool {
        guard lhs.major == rhs.major else {
            return lhs.major < rhs.major
        }
        return lhs.minor.lexicographicallyPrecedes(rhs.minor)
    }

    /// The largest number of keys one call allocates; far above any batch, page, island or chunk.
    package static let maximumCount = 1 << 20

    /// `count` keys strictly between the bounds, in increasing order (DC 7.1).
    ///
    /// Free majors between the bounds are used when there are enough; otherwise the keys are fractions under
    /// `lower` (base-256 subdivision). `packing` decides where inside the free range the keys go:
    /// `.againstLower` and `.againstUpper` keep them next to that bound and leave the rest of the range free,
    /// which is what makes repeated insertions at one spot cheap (back-pagination counts down from the newer
    /// side, forward pagination and appends count up from the older side); `.spread` spaces them evenly at the
    /// shortest length that fits. An open side always packs against the other side.
    package static func between(_ lower: KeyBound, _ upper: KeyBound, count: Int, packing: KeyPacking) throws(OrderKeyError)
        -> [OrderKey]
    {
        guard (1...maximumCount).contains(count) else {
            throw .countOutOfRange(count)
        }
        if case .key(let low) = lower, case .key(let high) = upper, !(low < high) {
            throw .boundsNotIncreasing
        }
        let range = MajorRange(lower, upper)
        switch range.majors(count: count, packing: packing) {
        case .allocated(let majors):
            return majors.map(OrderKey.init(major:))
        case .tooFew:
            guard case .key(let low) = lower else {
                throw .exhausted
            }
            return try fractions(under: low, upper, count: count, packing: packing)
        }
    }

    /// Fractions of `low.major` between `low.minor` and the upper bound.
    private static func fractions(under low: OrderKey, _ upper: KeyBound, count: Int, packing: KeyPacking)
        throws(OrderKeyError) -> [OrderKey]
    {
        let ceiling: FractionCeiling =
            switch upper {
            case .key(let high) where high.major == low.major: .below(high.minor)
            case .key, .open: .one
            }
        let minors = try FractionAllocator(floor: low.minor, ceiling: ceiling).allocate(count: count, packing: packing)
        return try minors.map { minor throws(OrderKeyError) in try OrderKey(major: low.major, minor: minor) }
    }

    /// The bit flipped in the stored major so that negative majors sort before positive ones.
    private static let signBit: UInt64 = 1 << 63
}

/// One side of an insertion range.
package enum KeyBound: Sendable, Equatable {
    /// No item on this side (the start or the end of the sequence).
    case open
    /// The neighbouring item's key.
    case key(OrderKey)
}

/// Where `OrderKey.between` puts keys inside the room it finds (DC 7.1 allocation rules).
package enum KeyPacking: Sendable, Equatable {
    /// Evenly spaced at the shortest length that fits.
    case spread
    /// Next to the lower bound, leaving the room near the upper bound free (appends, forward fills, runs
    /// placed after an older neighbour).
    case againstLower
    /// Next to the upper bound, leaving the room near the lower bound free (back-pagination, prepends, runs
    /// placed before a newer neighbour).
    case againstUpper
}

/// Order keys bind as their stored BLOB.
extension OrderKey: SQLBindable {
    /// Binds the stored BLOB.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(bytes)
    }
}

/// Order keys read from timeline rows, refusing malformed bytes where they are found.
extension RowCursor {
    /// The order key at `index`; malformed bytes are `corruptRow(.outOfRange)`.
    package func orderKey(_ index: Int32) throws(StoreFailure) -> OrderKey {
        let bytes = try blob(index)
        do {
            return try OrderKey(bytes: bytes)
        } catch {
            throw failure(index, .outOfRange)
        }
    }
}

/// Why an order key could not be decoded or allocated.
package enum OrderKeyError: Error, Sendable, Equatable {
    /// A stored key holds fewer than the 8 bytes of its major.
    case tooShort(Int)
    /// The fraction ends in a zero byte.
    case trailingZero
    /// A request for fewer than one or more than `OrderKey.maximumCount` keys.
    case countOutOfRange(Int)
    /// The lower bound is not below the upper bound.
    case boundsNotIncreasing
    /// No key exists between the bounds (only below the smallest possible key).
    case exhausted
}
