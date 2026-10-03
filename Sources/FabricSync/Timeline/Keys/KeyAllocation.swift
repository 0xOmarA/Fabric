/// The whole majors strictly between two bounds, in the order-preserving unsigned form of `Int64`.
///
/// Majors are mapped to `UInt64` by flipping the sign bit, so the arithmetic of `OrderKey.between` never
/// overflows a signed integer and an open side is simply the end of the unsigned range.
struct MajorRange {
    /// The smallest free major, flipped; absent when the lower bound is the largest major.
    private let lowest: UInt64?
    /// The largest free major, flipped; absent when the upper bound is the smallest key of the smallest major.
    private let highest: UInt64?
    /// Which sides are open.
    private let openness: RangeOpenness

    /// The free majors between `lower` and `upper`.
    ///
    /// `(m, [])` lies strictly above a lower key of major `m` only for `m + 1` and up; it lies strictly below
    /// an upper key of major `m` for `m` itself when the upper key has a fraction, else from `m - 1` down.
    init(_ lower: KeyBound, _ upper: KeyBound) {
        switch lower {
        case .open:
            lowest = 0
        case .key(let key):
            let flipped = Self.flip(key.major)
            lowest = flipped == .max ? nil : flipped + 1
        }
        switch upper {
        case .open:
            highest = .max
        case .key(let key) where !key.minor.isEmpty:
            highest = Self.flip(key.major)
        case .key(let key):
            let flipped = Self.flip(key.major)
            highest = flipped == 0 ? nil : flipped - 1
        }
        openness =
            switch (lower, upper) {
            case (.open, .open): .both
            case (.open, .key): .lowerOpen
            case (.key, .open): .upperOpen
            case (.key, .key): .closed
            }
    }

    /// `count` majors packed or spread as asked, or `tooFew` when the range holds fewer than `count`.
    func majors(count: Int, packing: KeyPacking) -> MajorAllocation {
        guard let lowest, let highest, lowest <= highest, highest - lowest >= UInt64(count - 1) else {
            return .tooFew
        }
        let wanted = UInt64(count)
        let start: UInt64 =
            switch (openness, packing) {
            case (.both, _): Self.flip(0)
            case (.upperOpen, _), (.closed, .againstLower): lowest
            case (.lowerOpen, _), (.closed, .againstUpper): highest - (wanted - 1)
            case (.closed, .spread): lowest
            }
        let step: UInt64 =
            switch (openness, packing) {
            case (.closed, .spread): Self.spreadStep(width: highest - lowest, count: wanted)
            case (.both, _), (.upperOpen, _), (.lowerOpen, _), (.closed, .againstLower), (.closed, .againstUpper): 0
            }
        let majors = (0..<wanted).map { index in
            step == 0 ? start + index : start + (step * (index + 1) - 1)
        }
        return .allocated(majors.map(Self.unflip))
    }

    /// The spacing that spreads `count` majors evenly between two closed bounds `width + 2` majors apart
    /// (counted from the lower bound itself), or 0 when they only fit side by side; `step * count` stays below
    /// the distance, so the last major is never past the range and the first is never the lower bound.
    private static func spreadStep(width: UInt64, count: UInt64) -> UInt64 {
        let distance = width.addingReportingOverflow(2)
        let size = distance.overflow ? UInt64.max : distance.partialValue
        return size / (count + 1)
    }

    /// The order-preserving unsigned form of a major.
    private static func flip(_ major: Int64) -> UInt64 {
        UInt64(bitPattern: major) ^ (1 << 63)
    }

    /// The major of an unsigned form.
    private static func unflip(_ flipped: UInt64) -> Int64 {
        Int64(bitPattern: flipped ^ (1 << 63))
    }
}

/// What `MajorRange.majors` found.
enum MajorAllocation {
    /// The majors, increasing.
    case allocated([Int64])
    /// Fewer free majors than asked for.
    case tooFew
}

/// Which sides of a key range are open.
enum RangeOpenness {
    /// Both: the sequence is empty.
    case both
    /// Only the lower side: a prepend.
    case lowerOpen
    /// Only the upper side: an append.
    case upperOpen
    /// Neither.
    case closed
}

/// The upper end of a fraction range.
enum FractionCeiling {
    /// Below this fraction of the same major.
    case below([UInt8])
    /// Below the next major: any fraction above the floor fits.
    case one
}

/// Allocates fractions strictly between a floor fraction and a ceiling (DC 7.1: base-256 subdivision).
///
/// A fraction is read as a base-256 number `0.b1 b2 ...`. At depth `d` the candidates are the `d`-digit
/// numbers strictly between the floor (rounded down) and the ceiling (rounded up); the allocator picks the
/// shallowest depth with enough candidates. Packed requests ask for 2^16 times more candidates than keys, so a
/// key consumes at most a 2^-16 share of the free room and 10^5 insertions at one spot lengthen keys by a few
/// bytes only; spread requests take the shallowest depth that fits at all.
struct FractionAllocator {
    /// The fraction the keys must exceed.
    let floor: [UInt8]
    /// The bound the keys must stay below.
    let ceiling: FractionCeiling

    /// The deepest depth searched; unreachable for valid bounds, which always fit within a few bytes more than
    /// the longer bound.
    private static let maximumDepth = 4_096

    /// `count` increasing fractions, none ending in a zero byte.
    func allocate(count: Int, packing: KeyPacking) throws(OrderKeyError) -> [[UInt8]] {
        let wanted = UInt64(count)
        let threshold: UInt64 =
            switch packing {
            case .spread: wanted
            case .againstLower, .againstUpper: wanted << 16
            }
        for depth in 1...Self.maximumDepth {
            let low = Digits(floor, depth: depth, rounding: .down)
            let high = upperDigits(depth: depth)
            let distance = high.cappedDistance(above: low)
            guard distance > threshold else {
                continue
            }
            let candidates = distance - 1
            let values: [Digits] =
                switch packing {
                case .againstLower: (1...wanted).map { low.adding($0) }
                case .againstUpper: (1...wanted).reversed().map { high.subtracting($0) }
                case .spread: Self.spread(low: low, candidates: candidates, count: wanted)
                }
            return values.map(\.fraction)
        }
        throw .exhausted
    }

    /// The ceiling at `depth` digits, rounded up.
    private func upperDigits(depth: Int) -> Digits {
        switch ceiling {
        case .below(let fraction): Digits(fraction, depth: depth, rounding: .up)
        case .one: Digits.one(depth: depth)
        }
    }

    /// `count` values evenly spaced above `low` among `candidates` free values.
    private static func spread(low: Digits, candidates: UInt64, count: UInt64) -> [Digits] {
        let step = Swift.max(1, candidates / (count + 1))
        return (1...count).map { low.adding(step * $0) }
    }
}

/// A non-negative base-256 number of a fixed depth, with one extra leading digit for the carry into 1.0.
struct Digits {
    /// Digits, most significant first; `digits[0]` is the integer part (0 or 1).
    private var digits: [UInt8]

    /// A fraction cut or padded to `depth` digits, rounded as asked.
    init(_ fraction: [UInt8], depth: Int, rounding: DigitRounding) {
        let kept = Array(fraction.prefix(depth))
        let padded = [0] + kept + Array(repeating: UInt8(0), count: depth - kept.count)
        let truncated = fraction.count > depth
        switch (rounding, truncated) {
        case (.up, true): digits = Digits(digits: padded).adding(1).digits
        case (.up, false), (.down, _): digits = padded
        }
    }

    /// Exactly 1.0 at `depth` digits.
    static func one(depth: Int) -> Digits {
        Digits(digits: [1] + Array(repeating: 0, count: depth))
    }

    /// Wraps digits.
    private init(digits: [UInt8]) {
        self.digits = digits
    }

    /// `self - other` for `self >= other` of the same depth, saturating at 2^50 (far above any threshold).
    func cappedDistance(above other: Digits) -> UInt64 {
        var distance: Int64 = 0
        for (high, low) in zip(digits, other.digits) {
            distance = distance * 256 + Int64(high) - Int64(low)
            if distance > 1 << 42 {
                return 1 << 50
            }
        }
        return distance < 0 ? 0 : UInt64(distance)
    }

    /// `self + amount`; callers stay below 1.0.
    func adding(_ amount: UInt64) -> Digits {
        var result = digits
        var carry = amount
        for index in result.indices.reversed() where carry > 0 {
            let sum = UInt64(result[index]) + (carry & 0xFF)
            result[index] = UInt8(truncatingIfNeeded: sum)
            carry = (carry >> 8) + (sum >> 8)
        }
        return Digits(digits: result)
    }

    /// `self - amount`; callers stay above the floor.
    func subtracting(_ amount: UInt64) -> Digits {
        var result = digits
        var borrow = amount
        for index in result.indices.reversed() where borrow > 0 {
            let part = borrow & 0xFF
            borrow >>= 8
            if UInt64(result[index]) >= part {
                result[index] -= UInt8(part)
            } else {
                result[index] = UInt8(UInt64(result[index]) + 256 - part)
                borrow += 1
            }
        }
        return Digits(digits: result)
    }

    /// The fraction digits without the integer digit and without trailing zeros.
    var fraction: [UInt8] {
        var fraction = Array(digits.dropFirst())
        while fraction.last == 0 {
            fraction.removeLast()
        }
        return fraction
    }
}

/// How a fraction longer than the depth is cut.
enum DigitRounding {
    /// Toward zero (the floor of a range).
    case down
    /// Away from zero (the ceiling of a range).
    case up
}
