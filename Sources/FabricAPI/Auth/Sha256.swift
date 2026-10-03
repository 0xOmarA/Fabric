/// SHA-256 (FIPS 180-4) in plain Swift, for the PKCE S256 code challenge.
///
/// FabricAPI may import no cryptography framework (backbone 1.1) and does not depend on FabricCrypto, and
/// the challenge hashes one ASCII string of 64 characters once per sign-in, so a small portable
/// implementation is the simplest correct thing. The unit tests check it against the RFC 7636 appendix B
/// vector and against Python's `hashlib`.
enum Sha256 {
    /// The 32-byte digest of `message`.
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var state = initialState
        for block in padded(message).chunks(ofCount: 64) {
            compress(block, into: &state)
        }
        return state.flatMap { word in [UInt8(truncatingIfNeeded: word >> 24), UInt8(truncatingIfNeeded: word >> 16), UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word)] }
    }

    /// The message, a `1` bit, zeros, and the 64-bit big-endian bit length, in whole 64-byte blocks.
    private static func padded(_ message: [UInt8]) -> [UInt8] {
        let bitLength = UInt64(message.count) &* 8
        let zeros = (64 - (message.count + 9) % 64) % 64
        let length = (0..<8).map { UInt8(truncatingIfNeeded: bitLength >> (56 - 8 * UInt64($0))) }
        return message + [0x80] + [UInt8](repeating: 0, count: zeros) + length
    }

    /// One compression round over a 64-byte block.
    private static func compress(_ block: ArraySlice<UInt8>, into state: inout [UInt32]) {
        let bytes = Array(block)
        var schedule = (0..<16).map { index in
            (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(bytes[index * 4 + $1]) }
        }
        for index in 16..<64 {
            let previous15 = schedule[index - 15]
            let previous2 = schedule[index - 2]
            let small0 = rotate(previous15, 7) ^ rotate(previous15, 18) ^ (previous15 >> 3)
            let small1 = rotate(previous2, 17) ^ rotate(previous2, 19) ^ (previous2 >> 10)
            schedule.append(schedule[index - 16] &+ small0 &+ schedule[index - 7] &+ small1)
        }
        var working = state
        for index in 0..<64 {
            let sum1 = rotate(working[4], 6) ^ rotate(working[4], 11) ^ rotate(working[4], 25)
            let choice = (working[4] & working[5]) ^ (~working[4] & working[6])
            let first = working[7] &+ sum1 &+ choice &+ roundConstants[index] &+ schedule[index]
            let sum0 = rotate(working[0], 2) ^ rotate(working[0], 13) ^ rotate(working[0], 22)
            let majority = (working[0] & working[1]) ^ (working[0] & working[2]) ^ (working[1] & working[2])
            let second = sum0 &+ majority
            working = [first &+ second, working[0], working[1], working[2], working[3] &+ first, working[4], working[5], working[6]]
        }
        state = zip(state, working).map { $0 &+ $1 }
    }

    /// A 32-bit right rotation; `amount` is below 32.
    private static func rotate(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }

    /// The initial hash value: the fractional parts of the square roots of the first eight primes.
    private static let initialState: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]

    /// The round constants: the fractional parts of the cube roots of the first 64 primes.
    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]
}

/// Splitting an array into fixed-size slices.
extension Array {
    /// Consecutive slices of `count` elements; the last one may be shorter.
    fileprivate func chunks(ofCount count: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: self.count, by: count).map { self[$0..<Swift.min($0 + count, self.count)] }
    }
}

/// Unpadded URL-safe base64 (RFC 4648 section 5 without padding).
enum Base64URLText {
    /// The alphabet.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Encodes `bytes`.
    static func encode(_ bytes: [UInt8]) -> String {
        let characters = bytes.chunks(ofCount: 3).flatMap { chunk -> [UInt8] in
            let value = chunk.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } << (8 * UInt32(3 - chunk.count))
            return (0...chunk.count).map { alphabet[Int((value >> (18 - 6 * UInt32($0))) & 0x3F)] }
        }
        return String(decoding: characters, as: UTF8.self)
    }
}
