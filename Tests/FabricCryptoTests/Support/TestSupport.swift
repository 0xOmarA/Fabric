import FabricCore
@testable import FabricCrypto

/// Helpers shared by the FabricCrypto unit suites.
enum Hex {
    /// The bytes of a hexadecimal string; characters that are not hexadecimal digits are ignored, so
    /// vectors can be written in spaced groups as the RFCs print them.
    static func bytes(_ text: String) -> [UInt8] {
        let digits = text.compactMap { $0.hexDigitValue }
        return stride(from: 0, to: digits.count - 1, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
    }

    /// The lowercase hexadecimal form of `bytes`.
    static func string(_ bytes: [UInt8]) -> String {
        bytes.map { String($0, radix: 16).count == 1 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined()
    }
}

/// Reveals test secrets; test targets are outside the reveal allowlist rule, which covers `Sources/` only.
extension SecretBytes {
    /// The bytes, for assertions.
    var revealed: [UInt8] { withSecretBytes { $0 } }
}

/// A deterministic generator (SplitMix64), so keys drawn in tests are the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from a seed.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
