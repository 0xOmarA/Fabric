import FabricCore
import FabricCrypto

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
