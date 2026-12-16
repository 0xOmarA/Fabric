import FabricSync
import FabricTestTime
import Testing

/// Order keys (DC 7.1). Weaker oracle: these are property tests of Fabric's own allocator against the
/// properties DC 7.1 states (strict order, count, termination, length bound); no third-party implementation of
/// these keys exists. The timeline integration oracle (tuwunel's full history) complements them.
///
/// The properties run over a catalogue of boundary keys and over the exact bounds a long run of insertions at one
/// spot reaches, instead of a long random walk.
struct OrderKeyTests {
    /// For every pair of catalogue keys at most two apart in key order, and for each key against an open side (the
    /// catalogue crosses the smallest and largest majors, adjacent majors and fractions of one to eight bytes with the
    /// smallest and largest digits), counts of 1 and 3, and 257 between every fifth pair of neighbours, and every
    /// packing returns exactly that many keys, strictly increasing, strictly inside the bounds, with no fraction
    /// ending in a zero byte, at most four bytes longer than the longer bound's fraction, and decoding back from their
    /// stored bytes. The only refusals are prepends with fewer whole majors below the upper key than keys asked for.
    @Test func orderKeyBetweenIsStrictAndBounded() throws {
        // Arrange
        let majors: [Int64] = [.min, .min + 1, -1, 0, 1, 5, 6, .max - 1, .max]
        let minors: [[UInt8]] = [[], [1], [0x7F], [0xFF], [0, 1], [0xFF, 0xFF], [1, 0xFF], [0xFF, 0, 1], Array(repeating: 0xFF, count: 8),
                                 Array(repeating: 0, count: 7) + [1]]
        let catalogue = try majors.flatMap { major in try minors.map { minor in try OrderKey(major: major, minor: minor) } }.sorted()
        var requests: [KeyRequest] = KeyRequest.all(.open, .open, counts: [1, 3])
        for (index, key) in catalogue.enumerated() {
            requests += KeyRequest.all(.open, .key(key), counts: [1, 3]) + KeyRequest.all(.key(key), .open, counts: [1, 3])
            for upper in catalogue.dropFirst(index + 1).prefix(2) {
                requests += KeyRequest.all(.key(key), .key(upper), counts: index % 5 == 0 && upper == catalogue[index + 1] ? [1, 3, 257] : [1, 3])
            }
        }

        // Act
        var violations: [String] = []
        var refused: [String] = []
        for request in requests {
            switch Result(catching: { () throws(OrderKeyError) in
                try OrderKey.between(request.lower, request.upper, count: request.count, packing: request.packing)
            }) {
            case .success(let keys):
                violations += try request.violations(of: keys).map { "\(request): \($0)" }
            case .failure(.exhausted):
                refused.append("\(request)")
            case .failure(let refusal):
                violations.append("\(request): refused, \(refusal)")
            }
        }
        let prependsWithoutRoom = requests.filter(\.isPrependWithoutRoom).map(\.description)

        // Assert
        #expect(catalogue.count == 90)
        #expect(requests.count == 2 * 3 * (1 + 2 * 90 + 89 + 88) + 3 * 18)
        #expect(violations.isEmpty, "\(violations.prefix(5))")
        #expect(refused == prependsWithoutRoom)
        #expect(refused.count == 2 * 3 + 9 * 1 * 3 + 1 * 3 + 9 * 1 * 3)
    }

    /// One spot filled again and again stays at three-byte fractions: right after a key (always packing against the
    /// newer key) the first insertion between majors 5 and 6 is the fraction FFFFFF and every later one is one less,
    /// so the 100,000th insertion gives FE7960; right before a key (packing against the older one) the first is
    /// 000001 and the 100,000th is 0186A0. A fraction grows by one byte only once its free room is no longer above
    /// 2^16 candidates: the room 010001 still steps down within three bytes, the room 010000 takes four.
    @Test func oneSpotInsertionsStepByOneWithinThreeBytesUntilTheirRoomRunsOut() throws {
        // Arrange
        let low = OrderKey(major: 5)
        let high = OrderKey(major: 6)
        let afterStep99999 = try OrderKey(major: 5, minor: Self.bytes((1 << 24) - 99_999))
        let beforeStep99999 = try OrderKey(major: 5, minor: Self.bytes(99_999))
        let lastRoomAfter = try OrderKey(major: 5, minor: [0x01, 0x00, 0x01])
        let exhaustedRoomAfter = try OrderKey(major: 5, minor: [0x01])
        let lastRoomBefore = try OrderKey(major: 5, minor: [0xFE, 0xFF, 0xFF])
        let exhaustedRoomBefore = try OrderKey(major: 5, minor: [0xFF])

        // Act
        let firstAfter = try OrderKey.between(.key(low), .key(high), count: 1, packing: .againstUpper)
        let secondAfter = try OrderKey.between(.key(low), .key(try OrderKey(major: 5, minor: [0xFF, 0xFF, 0xFF])), count: 1, packing: .againstUpper)
        let hundredThousandthAfter = try OrderKey.between(.key(low), .key(afterStep99999), count: 1, packing: .againstUpper)
        let firstBefore = try OrderKey.between(.key(low), .key(high), count: 1, packing: .againstLower)
        let hundredThousandthBefore = try OrderKey.between(.key(beforeStep99999), .key(high), count: 1, packing: .againstLower)
        let shrinkingAfter = try OrderKey.between(.key(low), .key(lastRoomAfter), count: 1, packing: .againstUpper)
        let deeperAfter = try OrderKey.between(.key(low), .key(exhaustedRoomAfter), count: 1, packing: .againstUpper)
        let shrinkingBefore = try OrderKey.between(.key(lastRoomBefore), .key(high), count: 1, packing: .againstLower)
        let deeperBefore = try OrderKey.between(.key(exhaustedRoomBefore), .key(high), count: 1, packing: .againstLower)

        // Assert
        #expect(firstAfter == [try OrderKey(major: 5, minor: [0xFF, 0xFF, 0xFF])])
        #expect(secondAfter == [try OrderKey(major: 5, minor: [0xFF, 0xFF, 0xFE])])
        #expect(hundredThousandthAfter == [try OrderKey(major: 5, minor: [0xFE, 0x79, 0x60])])
        #expect(firstBefore == [try OrderKey(major: 5, minor: [0x00, 0x00, 0x01])])
        #expect(hundredThousandthBefore == [try OrderKey(major: 5, minor: [0x01, 0x86, 0xA0])])
        #expect(shrinkingAfter == [try OrderKey(major: 5, minor: [0x01])])
        #expect(deeperAfter == [try OrderKey(major: 5, minor: [0x00, 0xFF, 0xFF, 0xFF])])
        #expect(shrinkingBefore == [try OrderKey(major: 5, minor: [0xFF])])
        #expect(deeperBefore == [try OrderKey(major: 5, minor: [0xFF, 0x00, 0x00, 0x01])])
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
        var random = SplitMix64(seed: 0x5EED_0002)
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

    /// The three big-endian bytes of `value`, below 2^24 and not a multiple of 256.
    private static func bytes(_ value: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }
}

/// One request of `orderKeyBetweenIsStrictAndBounded`: a range, a count and a packing.
private struct KeyRequest: CustomStringConvertible {
    /// The older side.
    let lower: KeyBound
    /// The newer side.
    let upper: KeyBound
    /// The keys asked for.
    let count: Int
    /// Where they go.
    let packing: KeyPacking

    /// The requests for every count of `counts` and every packing between `lower` and `upper`.
    static func all(_ lower: KeyBound, _ upper: KeyBound, counts: [Int]) -> [KeyRequest] {
        counts.flatMap { count in
            [KeyPacking.spread, .againstLower, .againstUpper].map { KeyRequest(lower: lower, upper: upper, count: count, packing: $0) }
        }
    }

    /// The request as `lower..upper count packing`, `open` for an open side.
    var description: String {
        "\(Self.name(lower))..\(Self.name(upper)) \(count) \(packing)"
    }

    /// Whether the request is a prepend (open lower side, so no fraction can be made) below an upper key with fewer
    /// whole majors under it than keys asked for: `(m, [])` is below `(u, f)` for every major `m < u`, and for `u`
    /// itself when `f` is not empty.
    var isPrependWithoutRoom: Bool {
        guard case .open = lower, case .key(let high) = upper else {
            return false
        }
        let majorsBelow = UInt64(bitPattern: high.major) ^ (1 << 63)
        return majorsBelow < UInt64(count) - (high.minor.isEmpty ? 0 : 1)
    }

    /// What is wrong with `keys` as the answer: a wrong count, an order, a bound or a trailing zero violated, a
    /// fraction more than four bytes longer than the bounds', or a stored form that does not decode back.
    func violations(of keys: [OrderKey]) throws -> [String] {
        var found: [String] = []
        if keys.count != count {
            found.append("\(keys.count) keys")
        }
        if zip(keys, keys.dropFirst()).contains(where: { !($0 < $1) }) {
            found.append("not increasing")
        }
        if case .key(let low) = lower, let first = keys.first, !(low < first) {
            found.append("\(first) not above the lower bound")
        }
        if case .key(let high) = upper, let last = keys.last, !(last < high) {
            found.append("\(last) not below the upper bound")
        }
        if keys.contains(where: { $0.minor.last == 0 }) {
            found.append("a fraction ends in a zero byte")
        }
        let longestBound = [lower, upper].map { bound in if case .key(let key) = bound { key.minor.count } else { 0 } }.max() ?? 0
        if let longest = keys.map(\.minor.count).max(), longest > longestBound + 4 {
            found.append("a fraction of \(longest) bytes")
        }
        if try keys.map({ key in try OrderKey(bytes: key.bytes) }) != keys {
            found.append("a stored form decodes to another key")
        }
        return found
    }

    /// The key of a closed side, `open` otherwise.
    private static func name(_ bound: KeyBound) -> String {
        switch bound {
        case .open: "open"
        case .key(let key): "\(key)"
        }
    }
}
