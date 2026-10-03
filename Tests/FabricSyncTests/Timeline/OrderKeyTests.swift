import FabricSync
import Testing

/// Order keys (DC 7.1). Weaker oracle: these are property tests of Fabric's own allocator against the
/// properties DC 7.1 states (strict order, count, termination, length bound); no third-party implementation of
/// these keys exists. The timeline integration oracle (tuwunel's full history) complements them.
struct OrderKeyTests {
    /// 10^5 random allocations between adjacent keys of a growing pool return exactly the asked number of keys,
    /// strictly increasing and strictly inside their bounds, whatever the packing; and 10^5 insertions at one
    /// spot (always right after one key, or always right before one, starting from adjacent majors so every
    /// key is a fraction) keep every key under 32 bytes.
    @Test func orderKeyBetweenIsStrictAndBounded() throws {
        // Arrange
        var random = SeededRandom(seed: 0x5EED_0001)
        var pool = [OrderKey(major: 0)]
        var violations: [String] = []
        let fixedLow = OrderKey(major: 5)
        let fixedHigh = OrderKey(major: 6)
        var afterOneKey = fixedHigh
        var beforeOneKey = fixedLow
        var longestAfter = 0
        var longestBefore = 0

        // Act
        for step in 0..<100_000 {
            let index = random.below(pool.count + 1)
            let lower: KeyBound = index == 0 ? .open : .key(pool[index - 1])
            let upper: KeyBound = index == pool.count ? .open : .key(pool[index])
            let count = 1 + random.below(3)
            let packing = [KeyPacking.spread, .againstLower, .againstUpper][random.below(3)]
            let keys = try OrderKey.between(lower, upper, count: count, packing: packing)
            if keys.count != count || zip(keys, keys.dropFirst()).contains(where: { !($0 < $1) }) {
                violations.append("step \(step): not \(count) increasing keys")
            }
            if case .key(let low) = lower, let first = keys.first, !(low < first) {
                violations.append("step \(step): \(first) not above \(low)")
            }
            if case .key(let high) = upper, let last = keys.last, !(last < high) {
                violations.append("step \(step): \(last) not below \(high)")
            }
            pool.insert(contentsOf: keys, at: index)
            if pool.count > 2_000 {
                pool = Array(pool[(pool.count / 2)...])
            }
            guard let after = try OrderKey.between(.key(fixedLow), .key(afterOneKey), count: 1, packing: .againstUpper).first,
                let before = try OrderKey.between(.key(beforeOneKey), .key(fixedHigh), count: 1, packing: .againstLower).first
            else {
                violations.append("step \(step): no key at the fixed spot")
                continue
            }
            if !(fixedLow < after && after < afterOneKey) || !(beforeOneKey < before && before < fixedHigh) {
                violations.append("step \(step): a fixed-spot key left its range")
            }
            afterOneKey = after
            beforeOneKey = before
            longestAfter = max(longestAfter, after.bytes.count)
            longestBefore = max(longestBefore, before.bytes.count)
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(5))")
        #expect(longestAfter < 32)
        #expect(longestBefore < 32)
        #expect(afterOneKey.major == 5 && !afterOneKey.minor.isEmpty)
        #expect(beforeOneKey.major == 5 && !beforeOneKey.minor.isEmpty)
    }

    /// Free majors are used before fractions: appends after a key count up from the next major, back-pagination
    /// into a gap between majors 10 and 20 counts down from 19, and a spread request spaces majors evenly.
    @Test func freeMajorsArePackedAgainstTheAskedSide() throws {
        // Arrange
        let low = OrderKey(major: 10)
        let high = OrderKey(major: 20)

        // Act
        let appended = try OrderKey.between(.key(low), .open, count: 3, packing: .againstUpper)
        let countedDown = try OrderKey.between(.key(low), .key(high), count: 3, packing: .againstUpper)
        let countedUp = try OrderKey.between(.key(low), .key(high), count: 3, packing: .againstLower)
        let spread = try OrderKey.between(.key(low), .key(high), count: 2, packing: .spread)
        let first = try OrderKey.between(.open, .open, count: 2, packing: .spread)

        // Assert
        #expect(appended.map(\.major) == [11, 12, 13])
        #expect(countedDown.map(\.major) == [17, 18, 19])
        #expect(countedUp.map(\.major) == [11, 12, 13])
        #expect(spread.map(\.major) == [13, 16])
        #expect(first.map(\.major) == [0, 1])
        #expect((appended + countedDown + countedUp + spread + first).allSatisfy { $0.minor.isEmpty })
    }

    /// Stored bytes sort exactly like keys (sign-flipped big-endian major, then the fraction), and decode back
    /// to the same key, for random keys including negative majors and fractions.
    @Test func storedBytesSortLikeKeysAndRoundTrip() throws {
        // Arrange
        var random = SeededRandom(seed: 0x5EED_0002)
        let keys = try (0..<2_000).map { _ in
            let major = [Int64.min, -1, 0, 1, Int64.max, Int64(random.below(1_000)) - 500][random.below(6)]
            let length = random.below(4)
            let minor = (0..<length).map { index in UInt8(index == length - 1 ? 1 + random.below(255) : random.below(256)) }
            return try OrderKey(major: major, minor: minor)
        }

        // Act
        let pairs = zip(keys, keys.dropFirst())
        let disagreements = pairs.filter { pair in (pair.0 < pair.1) != pair.0.bytes.lexicographicallyPrecedes(pair.1.bytes) }
        let decoded = try keys.map { key in try OrderKey(bytes: key.bytes) }

        // Assert
        #expect(disagreements.isEmpty)
        #expect(decoded == keys)
        #expect(OrderKey(major: -1).bytes == [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(OrderKey(major: 0).bytes == [0x80, 0, 0, 0, 0, 0, 0, 0])
    }

    /// Malformed stored keys and impossible requests are typed failures: fewer than 8 bytes, a trailing zero
    /// byte, bounds out of order, a count of zero, and no room below the smallest key.
    @Test func malformedKeysAndImpossibleRequestsAreRefused() throws {
        // Arrange
        let smallest = OrderKey(major: .min)
        let five = OrderKey(major: 5)

        // Act
        let short = Result { () throws(OrderKeyError) in try OrderKey(bytes: [1, 2, 3]) }
        let trailing = Result { () throws(OrderKeyError) in try OrderKey(bytes: [0x80, 0, 0, 0, 0, 0, 0, 5, 7, 0]) }
        let reversed = Result { () throws(OrderKeyError) in try OrderKey.between(.key(five), .key(smallest), count: 1, packing: .spread) }
        let none = Result { () throws(OrderKeyError) in try OrderKey.between(.open, .open, count: 0, packing: .spread) }
        let belowSmallest = Result { () throws(OrderKeyError) in try OrderKey.between(.open, .key(smallest), count: 1, packing: .spread) }

        // Assert
        #expect(throws: OrderKeyError.tooShort(3)) { try short.get() }
        #expect(throws: OrderKeyError.trailingZero) { try trailing.get() }
        #expect(throws: OrderKeyError.boundsNotIncreasing) { try reversed.get() }
        #expect(throws: OrderKeyError.countOutOfRange(0)) { try none.get() }
        #expect(throws: OrderKeyError.exhausted) { try belowSmallest.get() }
    }
}
