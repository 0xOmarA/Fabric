/// An element of GF(2^255 − 19), the field under both Curve25519 and Ed25519, used only to validate public
/// keys (EI 1.3, C65).
///
/// CryptoKit accepts any 32 bytes as an Ed25519 public key and verifies the universal forgery under the
/// identity point, and it accepts low-order Curve25519 points until an agreement fails. Deciding whether an
/// encoding names a small-order point, or names a point at all, needs arithmetic modulo p, which CryptoKit
/// does not expose. Five 51-bit limbs with 128-bit products keep every intermediate value in range, so the
/// wrapping operators below never actually wrap. The inputs are public keys, so variable time is acceptable.
struct FieldElement: Equatable {
    /// Bits 0 to 50.
    private let l0: UInt64
    /// Bits 51 to 101.
    private let l1: UInt64
    /// Bits 102 to 152.
    private let l2: UInt64
    /// Bits 153 to 203.
    private let l3: UInt64
    /// Bits 204 to 254.
    private let l4: UInt64

    /// The low 51 bits.
    private static let mask: UInt64 = (1 << 51) - 1

    /// Zero.
    static let zero = FieldElement(l0: 0, l1: 0, l2: 0, l3: 0, l4: 0)
    /// One.
    static let one = FieldElement(l0: 1, l1: 0, l2: 0, l3: 0, l4: 0)
    /// The Edwards curve constant d = −121665/121666.
    static let edwardsD = FieldElement(littleEndian: [
        0xA3, 0x78, 0x59, 0x13, 0xCA, 0x4D, 0xEB, 0x75, 0xAB, 0xD8, 0x41, 0x41, 0x4D, 0x0A, 0x70, 0x00,
        0x98, 0xE8, 0x79, 0x77, 0x79, 0x40, 0xC7, 0x8C, 0x73, 0xFE, 0x6F, 0x2B, 0xEE, 0x6C, 0x03, 0x52,
    ])

    /// Loads 32 little-endian bytes, ignoring bit 255 as RFC 7748 and RFC 8032 decoders do; values in
    /// [p, 2^255) are accepted and reduce modulo p.
    init(littleEndian bytes: [UInt8]) {
        let words = stride(from: 0, to: 32, by: 8).map { start in
            bytes.dropFirst(start).prefix(8).enumerated().reduce(UInt64(0)) { word, byte in
                word | (UInt64(byte.element) << (8 * byte.offset))
            }
        }
        let padded = words + Array(repeating: 0, count: max(0, 4 - words.count))
        self.init(
            l0: padded[0] & Self.mask,
            l1: ((padded[0] >> 51) | (padded[1] << 13)) & Self.mask,
            l2: ((padded[1] >> 38) | (padded[2] << 26)) & Self.mask,
            l3: ((padded[2] >> 25) | (padded[3] << 39)) & Self.mask,
            l4: (padded[3] >> 12) & Self.mask)
    }

    /// The canonical 32-byte little-endian encoding, fully reduced below p.
    var canonicalBytes: [UInt8] {
        let weak = carried()
        /* quotient is 1 exactly when the value is at least p: it is the carry out of bit 255 of value + 19. */
        let quotient = [weak.l1, weak.l2, weak.l3, weak.l4].reduce((weak.l0 &+ 19) >> 51) { carry, limb in
            (limb &+ carry) >> 51
        }
        let limbs = [weak.l1, weak.l2, weak.l3, weak.l4].reduce(into: [weak.l0 &+ 19 &* quotient]) { limbs, limb in
            let previous = limbs.removeLast()
            limbs.append(previous & Self.mask)
            limbs.append(limb &+ (previous >> 51))
        }
        .enumerated().map { $0.offset == 4 ? $0.element & Self.mask : $0.element }
        let words = [
            limbs[0] | (limbs[1] << 51),
            (limbs[1] >> 13) | (limbs[2] << 38),
            (limbs[2] >> 26) | (limbs[3] << 25),
            (limbs[3] >> 39) | (limbs[4] << 12),
        ]
        return words.flatMap { word in (0..<8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    }

    /// The sum.
    static func + (lhs: FieldElement, rhs: FieldElement) -> FieldElement {
        FieldElement(
            l0: lhs.l0 &+ rhs.l0, l1: lhs.l1 &+ rhs.l1, l2: lhs.l2 &+ rhs.l2, l3: lhs.l3 &+ rhs.l3,
            l4: lhs.l4 &+ rhs.l4
        ).carried()
    }

    /// The difference, computed as `lhs + 2p − rhs` so no limb goes negative.
    static func - (lhs: FieldElement, rhs: FieldElement) -> FieldElement {
        let left = lhs.carried()
        let right = rhs.carried()
        return FieldElement(
            l0: left.l0 &+ 0xF_FFFF_FFFF_FFDA &- right.l0, l1: left.l1 &+ 0xF_FFFF_FFFF_FFFE &- right.l1,
            l2: left.l2 &+ 0xF_FFFF_FFFF_FFFE &- right.l2, l3: left.l3 &+ 0xF_FFFF_FFFF_FFFE &- right.l3,
            l4: left.l4 &+ 0xF_FFFF_FFFF_FFFE &- right.l4
        ).carried()
    }

    /// The product, reduced with 2^255 ≡ 19. Written out limb by limb without arrays: key validation runs
    /// some 270 of these per Ed25519 key.
    static func * (lhs: FieldElement, rhs: FieldElement) -> FieldElement {
        let b1 = rhs.l1 &* 19
        let b2 = rhs.l2 &* 19
        let b3 = rhs.l3 &* 19
        let b4 = rhs.l4 &* 19
        let r0 = sum(
            product(lhs.l0, rhs.l0), product(lhs.l1, b4), product(lhs.l2, b3), product(lhs.l3, b2), product(lhs.l4, b1))
        let r1 = sum(
            product(lhs.l0, rhs.l1), product(lhs.l1, rhs.l0), product(lhs.l2, b4), product(lhs.l3, b3), product(lhs.l4, b2))
        let r2 = sum(
            product(lhs.l0, rhs.l2), product(lhs.l1, rhs.l1), product(lhs.l2, rhs.l0), product(lhs.l3, b4), product(lhs.l4, b3))
        let r3 = sum(
            product(lhs.l0, rhs.l3), product(lhs.l1, rhs.l2), product(lhs.l2, rhs.l1), product(lhs.l3, rhs.l0), product(lhs.l4, b4))
        let r4 = sum(
            product(lhs.l0, rhs.l4), product(lhs.l1, rhs.l3), product(lhs.l2, rhs.l2), product(lhs.l3, rhs.l1),
            product(lhs.l4, rhs.l0))
        return reduceWide(WideLimbs(r0: r0, r1: r1, r2: r2, r3: r3, r4: r4))
    }

    /// The square.
    var squared: FieldElement { self * self }

    /// The element squared `count` times in a row.
    func squared(times count: Int) -> FieldElement {
        (0..<count).reduce(self) { value, _ in value.squared }
    }

    /// z^((p − 5) / 8), the exponent of the square-root-ratio computation (the addition chain of the ref10
    /// implementation: 254 squarings and 11 multiplications).
    var powerP58: FieldElement {
        let z2 = squared
        let z9 = squared(times: 3) * self
        let z11 = z2 * z9
        let z2_5_0 = z11.squared * z9
        let z2_10_0 = z2_5_0.squared(times: 5) * z2_5_0
        let z2_20_0 = z2_10_0.squared(times: 10) * z2_10_0
        let z2_40_0 = z2_20_0.squared(times: 20) * z2_20_0
        let z2_50_0 = z2_40_0.squared(times: 10) * z2_10_0
        let z2_100_0 = z2_50_0.squared(times: 50) * z2_50_0
        let z2_200_0 = z2_100_0.squared(times: 100) * z2_100_0
        let z2_250_0 = z2_200_0.squared(times: 50) * z2_50_0
        return z2_250_0.squared(times: 2) * self
    }

    /// Whether this is zero modulo p.
    var isZero: Bool { canonicalBytes.allSatisfy { $0 == 0 } }

    /// Equality modulo p.
    static func == (lhs: FieldElement, rhs: FieldElement) -> Bool {
        lhs.canonicalBytes == rhs.canonicalBytes
    }

    /// Limbs as given.
    private init(l0: UInt64, l1: UInt64, l2: UInt64, l3: UInt64, l4: UInt64) {
        self.l0 = l0
        self.l1 = l1
        self.l2 = l2
        self.l3 = l3
        self.l4 = l4
    }

    /// The same value with every limb below 2^51 plus a small carry into limb 0.
    private func carried() -> FieldElement {
        Self.reduceWide(WideLimbs(r0: UInt128(l0), r1: UInt128(l1), r2: UInt128(l2), r3: UInt128(l3), r4: UInt128(l4)))
    }

    /// The full 128-bit product of two limbs (below 2^52 and 2^57, so it never wraps).
    private static func product(_ lhs: UInt64, _ rhs: UInt64) -> UInt128 {
        UInt128(lhs) &* UInt128(rhs)
    }

    /// The sum of five products (below 2^112, so it never wraps).
    private static func sum(_ a: UInt128, _ b: UInt128, _ c: UInt128, _ d: UInt128, _ e: UInt128) -> UInt128 {
        a &+ b &+ c &+ d &+ e
    }

    /// Carries five wide partial sums into 51-bit limbs, folding the top carry back with the factor 19.
    private static func reduceWide(_ wide: WideLimbs) -> FieldElement {
        let wideMask = UInt128(mask)
        let c0 = wide.r0 >> 51
        let s1 = wide.r1 &+ c0
        let c1 = s1 >> 51
        let s2 = wide.r2 &+ c1
        let c2 = s2 >> 51
        let s3 = wide.r3 &+ c2
        let c3 = s3 >> 51
        let s4 = wide.r4 &+ c3
        let c4 = s4 >> 51
        let folded = (wide.r0 & wideMask) &+ c4 &* 19
        let carry = folded >> 51
        return FieldElement(
            l0: UInt64(truncatingIfNeeded: folded & wideMask),
            l1: UInt64(truncatingIfNeeded: (s1 & wideMask) &+ carry),
            l2: UInt64(truncatingIfNeeded: s2 & wideMask),
            l3: UInt64(truncatingIfNeeded: s3 & wideMask),
            l4: UInt64(truncatingIfNeeded: s4 & wideMask))
    }
}

/// Five 128-bit partial sums of a product, before carrying into 51-bit limbs.
private struct WideLimbs {
    /// Weight 2^0.
    let r0: UInt128
    /// Weight 2^51.
    let r1: UInt128
    /// Weight 2^102.
    let r2: UInt128
    /// Weight 2^153.
    let r3: UInt128
    /// Weight 2^204.
    let r4: UInt128
}
