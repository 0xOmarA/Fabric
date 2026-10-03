/// Why a received key cannot be used (EI 1.3, C65).
package enum KeyValidationError: Error, Sendable, Equatable {
    /// Wrong number of bytes for the algorithm.
    case wrongLength(expected: Int, found: Int)
    /// A Curve25519 low-order point (canonical or non-canonical encoding), including all-zero.
    case lowOrderPoint
    /// An Ed25519 encoding that decompresses to no curve point (vodozemac rejects these when parsing).
    case notOnCurve
    /// Not valid unpadded or padded Base64.
    case badEncoding
}

/// The encodings of small-order points on Curve25519 and Ed25519, compared after reduction modulo p.
///
/// Both curves have eight small-order points. On the Montgomery form they share five u-coordinates (0, 1,
/// p − 1 and the two order-8 values); on the Edwards form they share five y-coordinates. An encoding is
/// small-order exactly when its value with bit 255 cleared, reduced modulo p, is one of those five, which
/// also catches the non-canonical spellings p and p + 1 and every variant with the top bit set.
enum SmallOrder {
    /// Canonical u-coordinates of the small-order Montgomery points.
    private static let montgomery: Set<[UInt8]> = [
        coordinate(0), coordinate(1), minusOne,
        [
            0xE0, 0xEB, 0x7A, 0x7C, 0x3B, 0x41, 0xB8, 0xAE, 0x16, 0x56, 0xE3, 0xFA, 0xF1, 0x9F, 0xC4, 0x6A,
            0xDA, 0x09, 0x8D, 0xEB, 0x9C, 0x32, 0xB1, 0xFD, 0x86, 0x62, 0x05, 0x16, 0x5F, 0x49, 0xB8, 0x00,
        ],
        [
            0x5F, 0x9C, 0x95, 0xBC, 0xA3, 0x50, 0x8C, 0x24, 0xB1, 0xD0, 0xB1, 0x55, 0x9C, 0x83, 0xEF, 0x5B,
            0x04, 0x44, 0x5C, 0xC4, 0x58, 0x1C, 0x8E, 0x86, 0xD8, 0x22, 0x4E, 0xDD, 0xD0, 0x9F, 0x11, 0x57,
        ],
    ]

    /// Canonical y-coordinates of the small-order Edwards points.
    private static let edwards: Set<[UInt8]> = [
        coordinate(0), coordinate(1), minusOne,
        [
            0x26, 0xE8, 0x95, 0x8F, 0xC2, 0xB2, 0x27, 0xB0, 0x45, 0xC3, 0xF4, 0x89, 0xF2, 0xEF, 0x98, 0xF0,
            0xD5, 0xDF, 0xAC, 0x05, 0xD3, 0xC6, 0x33, 0x39, 0xB1, 0x38, 0x02, 0x88, 0x6D, 0x53, 0xFC, 0x05,
        ],
        [
            0xC7, 0x17, 0x6A, 0x70, 0x3D, 0x4D, 0xD8, 0x4F, 0xBA, 0x3C, 0x0B, 0x76, 0x0D, 0x10, 0x67, 0x0F,
            0x2A, 0x20, 0x53, 0xFA, 0x2C, 0x39, 0xCC, 0xC6, 0x4E, 0xC7, 0xFD, 0x77, 0x92, 0xAC, 0x03, 0x7A,
        ],
    ]

    /// p − 1 in little-endian bytes.
    private static let minusOne: [UInt8] = [0xEC] + Array(repeating: 0xFF, count: 30) + [0x7F]

    /// Whether a 32-byte Curve25519 public key names a low-order point.
    static func isMontgomery(_ encoding: [UInt8]) -> Bool {
        montgomery.contains(FieldElement(littleEndian: encoding).canonicalBytes)
    }

    /// Whether a 32-byte Ed25519 encoding names a small-order point.
    static func isEdwards(_ encoding: [UInt8]) -> Bool {
        edwards.contains(FieldElement(littleEndian: encoding).canonicalBytes)
    }

    /// Whether a 32-byte Ed25519 encoding decompresses to a curve point: x² = (y² − 1) / (d·y² + 1) must
    /// have a solution, checked as in RFC 8032 section 5.1.3 without computing the square root of −1.
    static func isEdwardsPoint(_ encoding: [UInt8]) -> Bool {
        let y = FieldElement(littleEndian: encoding)
        let ySquared = y.squared
        let u = ySquared - .one
        let v = FieldElement.edwardsD * ySquared + .one
        let v3 = v.squared * v
        let x = u * v3 * (u * v3.squared * v).powerP58
        let vxx = v * x.squared
        return (vxx - u).isZero || (vxx + u).isZero
    }

    /// A small value as a 32-byte little-endian coordinate.
    private static func coordinate(_ value: UInt8) -> [UInt8] {
        [value] + Array(repeating: 0, count: 31)
    }
}
